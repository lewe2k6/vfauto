(function () {
  'use strict';

  var DATA = window.HANOI_FOOD_RADAR_DATA;
  if (!DATA || !DATA.grid) {
    var errEl = document.getElementById('diagMetricsText');
    if (errEl) errEl.textContent = 'Không tải được dữ liệu food_radar_data.js — thử tải lại trang!';
    return;
  }

  var GRID = DATA.grid;
  var HUBS = DATA.hubs || [];
  var RED_ZONES = DATA.redZones || [];

  var STORAGE_MODE_KEY = 'vf_map_relay_mode_v1';
  var ua = navigator.userAgent || '';
  var isAndroid = /Android/i.test(ua);
  var isIOS = /iPhone|iPad|iPod/i.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);

  // Build O(1) lookup map for 250m grid cells: key = r * cols + c -> index into GRID.cells
  var cellMap = Object.create(null);
  var cells = GRID.cells;
  var stride = GRID.stride || 5;
  var totalCells = Math.floor(cells.length / stride);
  for (var ci = 0; ci < totalCells; ci++) {
    var off = ci * stride;
    var r0 = cells[off];
    var c0 = cells[off + 1];
    cellMap[r0 * GRID.cols + c0] = off;
  }

  // DOM refs
  var subMetaText = document.getElementById('subMetaText');
  var diagRiskBadge = document.getElementById('diagRiskBadge');
  var diagLocTitle = document.getElementById('diagLocTitle');
  var diagMetricsText = document.getElementById('diagMetricsText');
  var resetToGpsBtn = document.getElementById('resetToGpsBtn');
  var hubSearchInput = document.getElementById('hubSearchInput');
  var filterChipRow = document.getElementById('filterChipRow');
  var gpsFabBtn = document.getElementById('gpsFabBtn');
  var heatFabBtn = document.getElementById('heatFabBtn');
  var hubFabBtn = document.getElementById('hubFabBtn');
  var redFabBtn = document.getElementById('redFabBtn');
  var themeFabBtn = document.getElementById('themeFabBtn');
  var hubDrawer = document.getElementById('hubDrawer');
  var drawerHeader = document.getElementById('drawerHeader');
  var drawerTitle = document.getElementById('drawerTitle');
  var drawerSub = document.getElementById('drawerSub');
  var drawerToggleBtn = document.getElementById('drawerToggleBtn');
  var hubListEl = document.getElementById('hubList');

  if (subMetaText) {
    var upd = DATA.updatedAt ? (' (' + DATA.updatedAt + ')') : '';
    subMetaText.textContent = 'DB ' + (DATA.sourceMerchants || 18832).toLocaleString('vi-VN') +
      ' quán' + upd + ' • ' + HUBS.length + ' bãi sạch • ' + RED_ZONES.length + ' ổ đỏ';
  }

  // State
  var activeMode = 'ALL';
  var maxRadiusKm = 6;
  var searchQueryNorm = '';
  var showHeat = true;
  var showHubs = true;
  var showRedZones = true;
  var isDarkBaseMap = true;
  var drawerState = 'normal'; // 'normal' | 'expanded' | 'collapsed'
  var selectedHubId = null;

  // Reference point (GPS or user-tapped coordinate or incoming ?lat=&lng= from map.html)
  var gpsPoint = null;
  var refPoint = { lat: 21.0038, lng: 105.8206, label: 'Trung tâm Hà Nội (Chạm bản đồ hoặc bấm GPS)', isCustom: false };

  function normalizeVN(s) {
    if (!s) return '';
    return String(s)
      .toLowerCase()
      .replace(/đ/g, 'd')
      .normalize('NFD')
      .replace(/[\u0300-\u036f]/g, '')
      .trim();
  }

  function escapeHtml(s) {
    return String(s || '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function haversineKm(lat1, lng1, lat2, lng2) {
    var R = 6371.0;
    var dLat = (lat2 - lat1) * Math.PI / 180;
    var dLng = (lng2 - lng1) * Math.PI / 180;
    var a = Math.sin(dLat / 2) * Math.sin(dLat / 2) +
            Math.cos(lat1 * Math.PI / 180) * Math.cos(lat2 * Math.PI / 180) *
            Math.sin(dLng / 2) * Math.sin(dLng / 2);
    return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  }

  function buildNavURI(lat, lng, label) {
    var savedMode = 'auto';
    try { savedMode = localStorage.getItem(STORAGE_MODE_KEY) || 'auto'; } catch (_) {}
    var dest = lat.toFixed(6) + ',' + lng.toFixed(6);
    if (savedMode === 'android_moto' || (savedMode === 'auto' && isAndroid)) {
      return 'google.navigation:q=' + dest + '&mode=l';
    }
    if (savedMode === 'ios_gmaps' || (savedMode === 'auto' && isIOS)) {
      return 'comgooglemaps://?daddr=' + dest + '&directionsmode=driving';
    }
    if (savedMode === 'apple_maps') {
      return 'http://maps.apple.com/?daddr=' + dest + '&dirflg=d';
    }
    return 'https://www.google.com/maps/dir/?api=1&destination=' + dest + '&travelmode=two-wheeler';
  }

  // Exact <1ms density query around any (lat, lng) using 250m spatial grid
  function queryFoodDensityAt(lat, lng) {
    var cRow = Math.floor((lat - GRID.latMin) / GRID.step);
    var cCol = Math.floor((lng - GRID.lngMin) / GRID.step);
    var span = 7; // 7 * 250m = 1.75km covers full 1.5km radius
    var c05 = 0, c10 = 0, c15 = 0, hot10 = 0, mall10 = 0, mall05 = 0;

    for (var dr = -span; dr <= span; dr++) {
      var rr = cRow + dr;
      if (rr < 0 || rr >= GRID.rows) continue;
      var cellLat = GRID.latMin + (rr + 0.5) * GRID.step;
      for (var dc = -span; dc <= span; dc++) {
        var cc = cCol + dc;
        if (cc < 0 || cc >= GRID.cols) continue;
        var off = cellMap[rr * GRID.cols + cc];
        if (off === undefined) continue;
        var cellLng = GRID.lngMin + (cc + 0.5) * GRID.step;
        var d = haversineKm(lat, lng, cellLat, cellLng);
        if (d <= 1.52) {
          var cnt = cells[off + 2];
          var hot = cells[off + 3];
          var mal = cells[off + 4];
          c15 += cnt;
          if (d <= 1.02) {
            c10 += cnt;
            hot10 += hot;
            mall10 += mal;
            if (d <= 0.55) {
              c05 += cnt;
              mall05 += mal;
            }
          }
        }
      }
    }

    var nearRed = null;
    var nearRedKm = 99;
    for (var i = 0; i < RED_ZONES.length; i++) {
      var rz = RED_ZONES[i];
      var dk = haversineKm(lat, lng, rz.lat, rz.lng);
      if (dk < nearRedKm) {
        nearRedKm = dk;
        nearRed = rz;
      }
    }

    var level = 'clean';
    var badge = 'BÃI SẠCH FOOD';
    if (c10 > 260 || mall05 >= 8 || (nearRed && nearRed.kind === 'TTTM' && nearRedKm <= 0.55)) {
      level = 'red';
      badge = 'Ổ FOOD / TTTM';
    } else if (c10 > 140 || c05 > 45 || mall10 >= 15) {
      level = 'heavy';
      badge = 'DÀY FOOD';
    } else if (c10 > 65 || c05 > 22) {
      level = 'ok';
      badge = 'TRUNG BÌNH';
    }

    return {
      c05: c05,
      c10: c10,
      c15: c15,
      hot10: hot10,
      mall10: mall10,
      mall05: mall05,
      level: level,
      badge: badge,
      nearRed: nearRed,
      nearRedKm: nearRedKm
    };
  }

  // =========================================================================
  // 1. LEAFLET MAP + FAST 60FPS CANVAS HEATMAP OVERLAY
  // =========================================================================
  var map = L.map('foodMap', {
    center: [21.0045, 105.8292],
    zoom: 12,
    minZoom: 10,
    maxZoom: 18,
    zoomControl: false,
    attributionControl: false
  });

  var darkTileLayer = L.tileLayer('https://mt{s}.google.com/vt/lyrs=m&hl=vi&x={x}&y={y}&z={z}', {
    subdomains: ['0', '1', '2', '3'],
    maxZoom: 19,
    className: 'gmaps-dark-tiles'
  }).addTo(map);

  var streetTileLayer = L.tileLayer('https://mt{s}.google.com/vt/lyrs=m&hl=vi&x={x}&y={y}&z={z}', {
    subdomains: ['0', '1', '2', '3'],
    maxZoom: 19
  });

  // Custom lightweight Canvas Heatmap Layer (zero extra CDN scripts, 60fps mobile)
  var FoodCanvasHeatLayer = L.Layer.extend({
    onAdd: function (m) {
      this._map = m;
      var canvas = L.DomUtil.create('canvas', 'leaflet-zoom-animated');
      canvas.style.position = 'absolute';
      canvas.style.pointerEvents = 'none';
      canvas.style.zIndex = '240';
      this._canvas = canvas;
      m.getPanes().overlayPane.appendChild(canvas);
      m.on('moveend zoomend resize', this._redraw, this);
      this._redraw();
    },
    onRemove: function (m) {
      m.off('moveend zoomend resize', this._redraw, this);
      if (this._canvas && this._canvas.parentNode) {
        this._canvas.parentNode.removeChild(this._canvas);
      }
      this._canvas = null;
      this._map = null;
    },
    _redraw: function () {
      if (!this._map || !this._canvas) return;
      var size = this._map.getSize();
      var topLeft = this._map.containerPointToLayerPoint([0, 0]);
      L.DomUtil.setPosition(this._canvas, topLeft);

      var dpr = Math.min(window.devicePixelRatio || 1, 2);
      this._canvas.width = Math.max(1, Math.round(size.x * dpr));
      this._canvas.height = Math.max(1, Math.round(size.y * dpr));
      this._canvas.style.width = size.x + 'px';
      this._canvas.style.height = size.y + 'px';

      var ctx = this._canvas.getContext('2d');
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, size.x, size.y);

      if (!showHeat) return;

      var zoom = this._map.getZoom();
      var bounds = this._map.getBounds().pad(0.08);
      var minLat = bounds.getSouth(), maxLat = bounds.getNorth();
      var minLng = bounds.getWest(), maxLng = bounds.getEast();

      // Radius scales nicely with zoom so 250m grid blends into smooth heat blobs
      var pxRadius = Math.max(8, Math.min(46, Math.pow(2, zoom - 11) * 11.5));

      for (var i = 0; i < totalCells; i++) {
        var off = i * stride;
        var lat = GRID.latMin + (cells[off] + 0.5) * GRID.step;
        if (lat < minLat || lat > maxLat) continue;
        var lng = GRID.lngMin + (cells[off + 1] + 0.5) * GRID.step;
        if (lng < minLng || lng > maxLng) continue;

        var cnt = cells[off + 2];
        var hot = cells[off + 3];
        var mal = cells[off + 4];
        var pt = this._map.latLngToContainerPoint([lat, lng]);

        var weight = cnt + hot * 4 + mal * 3;
        var rColor, gColor, bColor, alpha;
        if (mal >= 4 || weight >= 55) {
          // Extreme / TTTM magenta-crimson
          rColor = 239; gColor = 38; bColor = 102; alpha = isDarkBaseMap ? 0.58 : 0.48;
        } else if (weight >= 24) {
          // Dense food crimson-red
          rColor = 239; gColor = 68; bColor = 68; alpha = isDarkBaseMap ? 0.48 : 0.40;
        } else if (weight >= 10) {
          // Medium food orange
          rColor = 249; gColor = 115; bColor = 22; alpha = isDarkBaseMap ? 0.36 : 0.30;
        } else if (weight >= 4) {
          // Light-moderate amber
          rColor = 234; gColor = 179; bColor = 8; alpha = isDarkBaseMap ? 0.24 : 0.20;
        } else {
          // Sparse 1-3 shops faint gold
          rColor = 250; gColor = 204; bColor = 21; alpha = isDarkBaseMap ? 0.14 : 0.12;
        }

        var grad = ctx.createRadialGradient(pt.x, pt.y, 1, pt.x, pt.y, pxRadius);
        grad.addColorStop(0, 'rgba(' + rColor + ',' + gColor + ',' + bColor + ',' + alpha + ')');
        grad.addColorStop(0.55, 'rgba(' + rColor + ',' + gColor + ',' + bColor + ',' + (alpha * 0.48) + ')');
        grad.addColorStop(1, 'rgba(' + rColor + ',' + gColor + ',' + bColor + ',0)');
        ctx.fillStyle = grad;
        ctx.beginPath();
        ctx.arc(pt.x, pt.y, pxRadius, 0, Math.PI * 2);
        ctx.fill();
      }
    }
  });

  var heatLayer = new FoodCanvasHeatLayer().addTo(map);
  var redZoneGroup = L.layerGroup().addTo(map);
  var hubLayerGroup = L.layerGroup().addTo(map);
  var inspectLayerGroup = L.layerGroup().addTo(map);
  var gpsMarker = null;

  function renderRedZones() {
    redZoneGroup.clearLayers();
    if (!showRedZones) return;
    var zoom = map.getZoom();
    for (var i = 0; i < RED_ZONES.length; i++) {
      var rz = RED_ZONES[i];
      var isTTTM = rz.kind === 'TTTM';
      var strokeColor = isTTTM ? '#f43f5e' : '#f97316';
      var circle = L.circle([rz.lat, rz.lng], {
        radius: rz.r || 650,
        color: strokeColor,
        weight: 1.5,
        dashArray: isTTTM ? null : '5 5',
        fillColor: strokeColor,
        fillOpacity: isTTTM ? 0.14 : 0.09,
        interactive: true
      });
      circle.bindPopup(
        '<div style="font-weight:900;color:#fca5a5;margin-bottom:3px;">' + escapeHtml(rz.name) + '</div>' +
        '<div style="font-size:11px;color:#94a3b8;margin-bottom:6px;">' + escapeHtml(rz.district) + ' • ' + (isTTTM ? 'Ổ TTTM / Tầng Hầm' : 'Ổ Quán Food Dày Đặc') + '</div>' +
        '<div>≤500m: <strong>' + rz.c05 + ' quán</strong> • ≤1km: <strong>' + rz.c10 + ' quán</strong></div>' +
        '<div>Gian hàng TTTM: <strong>' + rz.mall10 + '</strong> • Quán &gt;2k đơn: <strong>' + rz.hot10 + '</strong></div>' +
        '<div style="margin-top:5px;font-size:11px;color:#fde68a;">Nên đứng ngoài vòng đỏ ' + (rz.r || 650) + 'm để tránh hít đơn Food!</div>'
      );
      redZoneGroup.addLayer(circle);

      if (zoom >= 13) {
        var shortNm = rz.name.replace(/^Ổ Food\s+/i, '').split('(')[0].trim();
        if (shortNm.length > 20) shortNm = shortNm.slice(0, 19) + '…';
        var icon = L.divIcon({
          className: '',
          html: '<div class="red-pin">' + (isTTTM ? 'TTTM ' : 'FOOD ') + escapeHtml(shortNm) + ' (' + rz.c10 + ')</div>',
          iconSize: [0, 0]
        });
        var mk = L.marker([rz.lat, rz.lng], { icon: icon, interactive: true });
        mk.bindPopup(circle.getPopup());
        redZoneGroup.addLayer(mk);
      }
    }
  }

  function renderHubPins(filteredHubs) {
    hubLayerGroup.clearLayers();
    if (!showHubs) return;
    var zoom = map.getZoom();
    var list = filteredHubs || HUBS;

    for (var i = 0; i < list.length; i++) {
      var h = list[i];
      var isSel = selectedHubId === h.id;
      var cls = h.score >= 70 ? 'clean-pin' : 'clean-pin mid';
      var shortNm = h.name.split('(')[0].split('–')[0].trim();
      if (shortNm.length > 22) shortNm = shortNm.slice(0, 21) + '…';
      var labelHtml = (zoom >= 13 || isSel)
        ? ('<div class="' + cls + '">' + h.score + ' • ' + escapeHtml(shortNm) + ' (' + h.c10 + ')</div>')
        : ('<div class="' + cls + '">' + h.score + ' (' + h.c10 + ')</div>');

      var mk = L.marker([h.lat, h.lng], {
        icon: L.divIcon({ className: '', html: labelHtml, iconSize: [0, 0] }),
        zIndexOffset: isSel ? 900 : 300
      });
      (function (hubObj) {
        mk.on('click', function (ev) {
          L.DomEvent.stopPropagation(ev);
          focusHub(hubObj, false);
        });
      })(h);
      hubLayerGroup.addLayer(mk);
    }
  }

  function renderInspectRings(lat, lng, diag) {
    inspectLayerGroup.clearLayers();
    var ringColor = diag.level === 'clean' ? '#34d399' : (diag.level === 'ok' ? '#fbbf24' : '#f87171');
    L.circle([lat, lng], {
      radius: 500,
      color: ringColor,
      weight: 2,
      dashArray: '4 4',
      fillColor: ringColor,
      fillOpacity: 0.08,
      interactive: false
    }).addTo(inspectLayerGroup);

    L.circle([lat, lng], {
      radius: 1000,
      color: '#38bdf8',
      weight: 1.4,
      dashArray: '6 6',
      fill: false,
      interactive: false
    }).addTo(inspectLayerGroup);

    L.circleMarker([lat, lng], {
      radius: 7,
      color: '#ffffff',
      weight: 2.5,
      fillColor: ringColor,
      fillOpacity: 1
    }).addTo(inspectLayerGroup);
  }

  function updateDiagnosticBanner(lat, lng, label) {
    var d = queryFoodDensityAt(lat, lng);
    diagRiskBadge.className = 'risk-badge risk-' + d.level;
    diagRiskBadge.textContent = d.badge;
    diagLocTitle.textContent = label || (lat.toFixed(5) + ', ' + lng.toFixed(5));

    var warnPart = '';
    if (d.nearRed && d.nearRedKm <= 1.0) {
      warnPart = ' • <strong style="color:#fca5a5;">Cách ' + escapeHtml(d.nearRed.name.split('(')[0].trim()) + ' ' + Math.round(d.nearRedKm * 1000) + 'm</strong>';
    }
    diagMetricsText.innerHTML =
      '≤500m: <strong>' + d.c05 + ' quán</strong> • ≤1km: <strong>' + d.c10 + ' quán</strong> • ≤1.5km: <strong>' + d.c15 + '</strong>' +
      ' • TTTM: <strong>' + d.mall10 + '</strong> • Quán &gt;2k: <strong>' + d.hot10 + '</strong>' + warnPart;

    renderInspectRings(lat, lng, d);
    return d;
  }

  // Rank & render clean hubs around current refPoint
  function getFilteredAndRankedHubs() {
    var list = [];
    for (var i = 0; i < HUBS.length; i++) {
      var h = HUBS[i];
      if (activeMode !== 'ALL' && h.tags.indexOf(activeMode) === -1) continue;
      if (searchQueryNorm) {
        var hay = normalizeVN(h.name + ' ' + h.district + ' ' + h.tip);
        if (hay.indexOf(searchQueryNorm) === -1) continue;
      }
      var dk = haversineKm(refPoint.lat, refPoint.lng, h.lat, h.lng);
      if (!searchQueryNorm && maxRadiusKm < 50 && dk > maxRadiusKm) continue;
      // Composite ranking: clean score strongly weighted, with proximity penalty so nearby clean hubs win
      var rankScore = h.score - dk * 4.2 + (h.tags.indexOf('MO_3_DON') !== -1 ? 4 : 0);
      list.push({ hub: h, distKm: dk, rankScore: rankScore });
    }
    list.sort(function (a, b) {
      if (b.rankScore !== a.rankScore) return b.rankScore - a.rankScore;
      return a.distKm - b.distKm;
    });
    return list;
  }

  function renderHubDrawer() {
    var ranked = getFilteredAndRankedHubs();
    var modeLabel = activeMode === 'ALL' ? 'Tất cả' :
      (activeMode === 'MO_3_DON' ? 'Mở 3 đơn đầu ngày' : (activeMode === 'EXPRESS' ? 'Express / Kho' : 'Bike xa'));
    var radLabel = (searchQueryNorm || maxRadiusKm >= 50) ? 'Toàn Hà Nội' : ('≤ ' + maxRadiusKm + 'km');

    drawerTitle.textContent = 'TOP ' + ranked.length + ' BÃI SẠCH FOOD (' + modeLabel + ' • ' + radLabel + ')';
    drawerSub.textContent = 'Tính khoảng cách từ: ' + refPoint.label;

    if (!ranked.length) {
      hubListEl.innerHTML =
        '<div style="padding:10px;font-size:12px;color:#94a3b8;text-align:center;">' +
        'Không có bãi sạch phù hợp trong bán kính ' + maxRadiusKm + 'km. Bấm <strong>≤ 10km</strong> hoặc <strong>Toàn HN</strong> để mở rộng!' +
        '</div>';
      renderHubPins([]);
      return;
    }

    var onlyHubs = ranked.map(function (x) { return x.hub; });
    renderHubPins(onlyHubs);

    var html = '';
    var cap = Math.min(ranked.length, 16);
    for (var i = 0; i < cap; i++) {
      var item = ranked[i];
      var h = item.hub;
      var scoreCls = h.score >= 70 ? 'hub-score' : 'hub-score mid';
      var navUrl = buildNavURI(h.lat, h.lng, h.name);
      var tagHtml = '';
      for (var t = 0; t < h.tags.length; t++) {
        var tg = h.tags[t];
        if (tg === 'MO_3_DON') {
          tagHtml += '<span class="hub-tag mo3">Mở 3 đơn</span>';
        } else if (tg === 'EXPRESS') {
          tagHtml += '<span class="hub-tag">Express/Kho</span>';
        } else if (tg === 'BIKE') {
          tagHtml += '<span class="hub-tag">Bike xa</span>';
        }
      }
      var threatLine = (h.threats && h.threats.length)
        ? ('<div class="hub-tip" style="color:#fda4af;">Quán đông gần nhất: ' + escapeHtml(h.threats.join(' • ')) + '</div>')
        : '';

      html +=
        '<div class="hub-card' + (selectedHubId === h.id ? ' selected' : '') + '" data-hub-id="' + escapeHtml(h.id) + '">' +
          '<div class="hub-row-top">' +
            '<div class="hub-name"><span class="' + scoreCls + '">' + h.score + '</span>' + escapeHtml(h.name) + '</div>' +
            '<div class="hub-dist">' + item.distKm.toFixed(1) + ' km</div>' +
          '</div>' +
          '<div class="hub-stats">' +
            '<span>' + escapeHtml(h.district) + '</span>' +
            '<span>• ≤500m: <strong style="color:#fff;">' + h.c05 + '</strong></span>' +
            '<span>• ≤1km: <strong style="color:#6ee7b7;">' + h.c10 + '</strong></span>' +
            '<span>• TTTM: <strong style="color:' + (h.mall10 > 0 ? '#fca5a5' : '#6ee7b7') + ';">' + h.mall10 + '</strong></span>' +
            tagHtml +
          '</div>' +
          '<div class="hub-tip">' + escapeHtml(h.tip) + '</div>' +
          threatLine +
          '<div class="hub-actions">' +
            '<a class="hub-btn-go" href="' + escapeHtml(navUrl) + '">Dẫn Đường Xe Máy</a>' +
            '<button type="button" class="hub-btn-view" data-view-hub="' + escapeHtml(h.id) + '">Soi Vòng 1km</button>' +
          '</div>' +
        '</div>';
    }
    hubListEl.innerHTML = html;
  }

  function focusHub(h, keepDrawer) {
    if (!h) return;
    selectedHubId = h.id;
    updateDiagnosticBanner(h.lat, h.lng, h.name + ' (' + h.district + ')');
    map.flyTo([h.lat, h.lng], 15, { duration: 0.55 });
    if (!keepDrawer && drawerState === 'expanded') {
      setDrawerState('normal');
    }
    renderHubDrawer();
  }

  function setDrawerState(next) {
    drawerState = next;
    hubDrawer.classList.remove('expanded', 'collapsed');
    if (next === 'expanded') {
      hubDrawer.classList.add('expanded');
      drawerToggleBtn.textContent = 'Thu gọn';
    } else if (next === 'collapsed') {
      hubDrawer.classList.add('collapsed');
      drawerToggleBtn.textContent = 'Xem danh sách';
    } else {
      drawerToggleBtn.textContent = 'Mở rộng';
    }
  }

  // =========================================================================
  // 2. EVENT HANDLERS (TAP MAP, FILTERS, SEARCH, GPS, THEME)
  // =========================================================================
  map.on('click', function (ev) {
    selectedHubId = null;
    refPoint = {
      lat: ev.latlng.lat,
      lng: ev.latlng.lng,
      label: 'Điểm vừa chấm (' + ev.latlng.lat.toFixed(4) + ', ' + ev.latlng.lng.toFixed(4) + ')',
      isCustom: true
    };
    updateDiagnosticBanner(refPoint.lat, refPoint.lng, refPoint.label);
    renderHubDrawer();
  });

  map.on('zoomend', function () {
    renderRedZones();
    renderHubDrawer();
  });

  filterChipRow.addEventListener('click', function (ev) {
    var btn = ev.target.closest('button');
    if (!btn) return;
    var mode = btn.getAttribute('data-mode');
    var rad = btn.getAttribute('data-rad');
    if (mode) {
      activeMode = mode;
      var mBtns = filterChipRow.querySelectorAll('[data-mode]');
      for (var i = 0; i < mBtns.length; i++) {
        mBtns[i].classList.toggle('active', mBtns[i].getAttribute('data-mode') === activeMode);
      }
      renderHubDrawer();
    } else if (rad) {
      maxRadiusKm = Number(rad) || 6;
      var rBtns = filterChipRow.querySelectorAll('[data-rad]');
      for (var j = 0; j < rBtns.length; j++) {
        rBtns[j].classList.toggle('rad-active', Number(rBtns[j].getAttribute('data-rad')) === maxRadiusKm);
      }
      renderHubDrawer();
    }
  });

  hubListEl.addEventListener('click', function (ev) {
    var viewBtn = ev.target.closest('[data-view-hub]');
    if (!viewBtn) return;
    var hid = viewBtn.getAttribute('data-view-hub');
    for (var i = 0; i < HUBS.length; i++) {
      if (HUBS[i].id === hid) {
        focusHub(HUBS[i], false);
        break;
      }
    }
  });

  drawerHeader.addEventListener('click', function () {
    if (drawerState === 'normal') setDrawerState('expanded');
    else if (drawerState === 'expanded') setDrawerState('collapsed');
    else setDrawerState('normal');
  });

  hubSearchInput.addEventListener('input', function () {
    searchQueryNorm = normalizeVN(hubSearchInput.value);
    renderHubDrawer();

    // If user typed a Red Zone name (e.g. "times", "royal", "aeon"), fly to it!
    if (searchQueryNorm.length >= 3) {
      for (var i = 0; i < RED_ZONES.length; i++) {
        var rz = RED_ZONES[i];
        if (normalizeVN(rz.name + ' ' + rz.district).indexOf(searchQueryNorm) !== -1) {
          var ranked = getFilteredAndRankedHubs();
          if (!ranked.length) {
            updateDiagnosticBanner(rz.lat, rz.lng, rz.name);
            map.flyTo([rz.lat, rz.lng], 14, { duration: 0.45 });
          }
          break;
        }
      }
    }
  });

  function locateUserGPS(flyToUser) {
    if (!navigator.geolocation) {
      diagLocTitle.textContent = 'Trình duyệt không hỗ trợ GPS — Chạm bản đồ để soi';
      return;
    }
    gpsFabBtn.classList.add('active');
    navigator.geolocation.getCurrentPosition(function (pos) {
      var lat = pos.coords.latitude;
      var lng = pos.coords.longitude;
      gpsPoint = { lat: lat, lng: lng };

      if (gpsMarker) map.removeLayer(gpsMarker);
      gpsMarker = L.circleMarker([lat, lng], {
        radius: 8,
        color: '#ffffff',
        weight: 2.5,
        fillColor: '#38bdf8',
        fillOpacity: 1
      }).addTo(map);

      if (flyToUser || !refPoint.isCustom) {
        selectedHubId = null;
        refPoint = { lat: lat, lng: lng, label: 'Vị trí GPS hiện tại của bạn', isCustom: false };
        updateDiagnosticBanner(lat, lng, refPoint.label);
        renderHubDrawer();
        if (flyToUser) {
          map.flyTo([lat, lng], 14, { duration: 0.65 });
        }
      }
    }, function () {
      gpsFabBtn.classList.remove('active');
      if (!refPoint.isCustom) {
        diagLocTitle.textContent = 'Chưa cấp quyền GPS — Chạm bất kỳ đâu trên bản đồ để soi!';
      }
    }, { enableHighAccuracy: true, timeout: 8000, maximumAge: 15000 });
  }

  gpsFabBtn.addEventListener('click', function () { locateUserGPS(true); });
  resetToGpsBtn.addEventListener('click', function () {
    if (gpsPoint) {
      selectedHubId = null;
      refPoint = { lat: gpsPoint.lat, lng: gpsPoint.lng, label: 'Vị trí GPS hiện tại của bạn', isCustom: false };
      updateDiagnosticBanner(refPoint.lat, refPoint.lng, refPoint.label);
      renderHubDrawer();
      map.flyTo([refPoint.lat, refPoint.lng], 14, { duration: 0.55 });
    } else {
      locateUserGPS(true);
    }
  });

  heatFabBtn.addEventListener('click', function () {
    showHeat = !showHeat;
    heatFabBtn.classList.toggle('active', showHeat);
    heatLayer._redraw();
  });

  hubFabBtn.addEventListener('click', function () {
    showHubs = !showHubs;
    hubFabBtn.classList.toggle('active', showHubs);
    renderHubDrawer();
  });

  redFabBtn.addEventListener('click', function () {
    showRedZones = !showRedZones;
    redFabBtn.classList.toggle('red-active', showRedZones);
    renderRedZones();
  });

  themeFabBtn.addEventListener('click', function () {
    isDarkBaseMap = !isDarkBaseMap;
    themeFabBtn.classList.toggle('active', !isDarkBaseMap);
    if (isDarkBaseMap) {
      if (map.hasLayer(streetTileLayer)) map.removeLayer(streetTileLayer);
      if (!map.hasLayer(darkTileLayer)) darkTileLayer.addTo(map);
    } else {
      if (map.hasLayer(darkTileLayer)) map.removeLayer(darkTileLayer);
      if (!map.hasLayer(streetTileLayer)) streetTileLayer.addTo(map);
    }
    heatLayer._redraw();
  });

  // Check incoming ?lat=&lng=&label= from docs/map.html (after receiving an order dropoff)
  function bootFromUrlOrGPS() {
    var handledUrl = false;
    try {
      var p = new URLSearchParams(window.location.search);
      var lat = parseFloat(p.get('lat') || '');
      var lng = parseFloat(p.get('lng') || '');
      var label = p.get('label') || '';
      if (isFinite(lat) && isFinite(lng) && lat > 20.7 && lat < 21.3 && lng > 105.4 && lng < 106.2) {
        handledUrl = true;
        refPoint = {
          lat: lat,
          lng: lng,
          label: label ? ('Điểm giao: ' + label) : ('Tọa độ: ' + lat.toFixed(4) + ', ' + lng.toFixed(4)),
          isCustom: true
        };
        map.setView([lat, lng], 14);
        updateDiagnosticBanner(lat, lng, refPoint.label);
      }
    } catch (_) {}

    renderRedZones();
    if (!handledUrl) {
      updateDiagnosticBanner(refPoint.lat, refPoint.lng, refPoint.label);
      locateUserGPS(true);
    } else {
      locateUserGPS(false);
    }
    renderHubDrawer();
  }

  bootFromUrlOrGPS();
})();
