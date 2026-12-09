#!/usr/bin/env python3
"""
Builds docs/food_radar_data.js directly from Resources/hanoi_food_index.zlib.
Generates:
  1. 250m x 250m Hanoi food density grid (total, hot>=2k, mall counts)
  2. 52 curated Bike/Express driver hubs scored with exact <=0.5km / <=1.0km / <=1.5km food counts
  3. 42 major TTTM & mega-food red zones with exact blast-radius metrics
"""

import json
import math
import os
import sys
import zlib
from collections import defaultdict
from datetime import datetime

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ZLIB_PATH = os.path.join(ROOT_DIR, "Resources", "hanoi_food_index.zlib")
OUT_JS_PATH = os.path.join(ROOT_DIR, "docs", "food_radar_data.js")

# Grid bounds covering entire Hanoi core + gateways (step 0.00225 deg ~= 250m N-S, 234m E-W)
LAT_MIN = 20.9000
LAT_MAX = 21.1790
LNG_MIN = 105.6950
LNG_MAX = 106.0055
GRID_STEP = 0.00225

# Curated real-world driver waiting hubs with Bike / Express / 2H parcel demand
# Format: (id, name, district, lat, lng, tags, tip)
CURATED_HUBS = [
    # --- HOANG MAI (5) ---
    ("hm_nuocngam", "Cổng Bến Xe Nước Ngầm (Mặt Ngọc Hồi)", "Hoàng Mai", 20.9613, 105.8427,
     ["BIKE", "EXPRESS"], "Đứng mặt Ngọc Hồi, cách Trần Thủ Độ >500m để né KFC & Katinat; ăn khách xe tỉnh đi xa + gửi hàng nhà xe."),
    ("hm_gamuda", "KĐT Gamuda Gardens / Rìa CV Yên Sở", "Hoàng Mai", 20.9672, 105.8688,
     ["BIKE", "EXPRESS"], "Sạch Food nhất quận Hoàng Mai (0 TTTM, 0 quán khủng); cư dân gọi Bike đi phố & Express đều."),
    ("hm_tamtrinh", "Tam Trinh Dưới / KCN Hoàng Mai – Yên Duyên", "Hoàng Mai", 20.9746, 105.8688,
     ["EXPRESS"], "Cụm kho sỉ & chuyển phát đoạn dưới MM Mega Market; không trồi lên Đền Lừ/Tân Mai."),
    ("hm_themanor", "The Manor Central Park (Mặt Nguyễn Xiển)", "Hoàng Mai", 20.9720, 105.8095,
     ["BIKE", "EXPRESS"], "Đứng sát mặt đường Nguyễn Xiển đón Bike/Express trục Vành đai 3; không chui sâu sang Kim Giang."),
    ("hm_nguyenkhoai", "Cụm Kho Nguyễn Khoái – Thanh Trì / Cảng HN", "Hoàng Mai", 20.9885, 105.8895,
     ["EXPRESS"], "Toàn kho hàng, bãi xe, vật tư ngoài đê; tránh đoạn đầu Vĩnh Hưng gần Times City."),

    # --- NAM TU LIEM (5) ---
    ("ntl_svd_mydinh", "Sân VĐ Mỹ Đình – Quảng Trường Lê Quang Đạo", "Nam Từ Liêm", 21.0206, 105.7642,
     ["BIKE", "EXPRESS"], "Rộng thoáng, gần như trống Food ở bán kính 500m; mạnh Bike đi Cầu Giấy/nội thành & Express văn phòng."),
    ("ntl_doducduc", "Ngã Tư Đỗ Đức Dục – TT Hội Nghị QG", "Nam Từ Liêm", 21.0058, 105.7848,
     ["BIKE", "EXPRESS"], "Né hẳn sang cổng Đỗ Đức Dục / Miếu Đầm (không dính sóng Big C hay Keangnam), ăn khách sự kiện & khách sạn."),
    ("ntl_smartcity", "Cổng Vinhomes Smart City (Mặt ĐL Thăng Long)", "Nam Từ Liêm", 21.0062, 105.7445,
     ["BIKE", "EXPRESS"], "Đứng cổng ngoài Đại lộ Thăng Long (tránh áp sát Vincom Mega Mall Smart City bên trong); cuốc Bike về phố rất đậm."),
    ("ntl_trinhvanbo", "Trục Trịnh Văn Bô – Xuân Phương", "Nam Từ Liêm", 21.0418, 105.7475,
     ["BIKE", "EXPRESS"], "Cửa ngõ Tây sạch Food, nhiều kho Shopee/Express 2H quanh Phương Canh & sinh viên đi xa."),
    ("ntl_daimo", "Ngã Tư Vạn Phúc – Đại Mỗ (Trục 70)", "Nam Từ Liêm", 20.9862, 105.7605,
     ["BIKE", "EXPRESS"], "Đứng trục đường 70 tránh sát Aeon Hà Đông; hốt đơn Express kho xưởng & Bike sang Thanh Xuân."),

    # --- BAC TU LIEM (4) ---
    ("btl_ngoaigiaodoan", "KĐT Ngoại Giao Đoàn (Mặt Võ Chí Công)", "Bắc Từ Liêm", 21.0698, 105.8022,
     ["BIKE", "EXPRESS"], "Đứng rìa Võ Chí Công – Xuân Tảo tránh khu ăn uống Xuân La; nhiều Bike sân bay/nội thành."),
    ("btl_ciputra", "Cổng KĐT Ciputra (Mặt Phạm Văn Đồng)", "Bắc Từ Liêm", 21.0765, 105.7928,
     ["BIKE", "EXPRESS"], "Cực sạch Food, cư dân/chuyên gia gọi Bike cuốc dài vào Ba Đình/Hoàn Kiếm & Nội Bài."),
    ("btl_kcn_minhkhai", "Cụm KCN Nam Thăng Long / Minh Khai – Nhổn", "Bắc Từ Liêm", 21.0575, 105.7420,
     ["EXPRESS", "BIKE"], "Nhiều kho bãi Express QL32 & sinh viên/công nhân đi xa; mật độ Food thấp."),
    ("btl_chancauthanglong", "Chân Cầu Thăng Long – Đông Ngạc (PVĐ)", "Bắc Từ Liêm", 21.0842, 105.7840,
     ["BIKE", "EXPRESS"], "Đón luồng khách qua cầu Thăng Long & cụm kho Đông Ngạc, gần như không dính Food."),

    # --- CAU GIAY (4) ---
    ("cg_bxmydinh", "Cổng Bến Xe Mỹ Đình (Mặt Phạm Hùng)", "Cầu Giấy", 21.0285, 105.7788,
     ["BIKE", "EXPRESS"], "Đứng sát cổng ra Phạm Hùng – Tôn Thất Thuyết, không lùi vào Đình Thôn/Mỹ Đình 2; cực mạnh Bike xa & gửi đồ nhà xe."),
    ("cg_cvcaugiay", "Công Viên Cầu Giấy – Mặt Thành Thái", "Cầu Giấy", 21.0278, 105.7908,
     ["BIKE", "EXPRESS"], "Giữa khu văn phòng Duy Tân/Thành Thái nhưng bám mép công viên giảm hẳn mật độ Food so với Dịch Vọng Hậu."),
    ("cg_namtrungyen", "KĐT Nam Trung Yên – Mạc Thái Tổ (Né Big C)", "Cầu Giấy", 21.0132, 105.7892,
     ["BIKE", "EXPRESS"], "Giữ cách Big C Thăng Long >700m, mạnh đơn văn phòng Trung Kính/Keangnam đi phố."),
    ("cg_daubuoi", "Vòng Xuyến Bưởi – Đầu Võ Chí Công", "Cầu Giấy", 21.0468, 105.8058,
     ["BIKE", "EXPRESS"], "Nút giao thoáng giữa Tây Hồ – Ba Đình – Cầu Giấy, né hẳn Chợ Bưởi sâu bên trong; mạnh Bike đi sân bay & phố."),

    # --- TAY HO (4) ---
    ("th_starlake", "KĐT Starlake Tây Hồ Tây (Nguyễn Văn Huyên)", "Tây Hồ", 21.0578, 105.7962,
     ["BIKE", "EXPRESS"], "Mặt đường đôi cực sạch Food (0 TTTM); ăn khách văn phòng & cư dân đi cuốc xa."),
    ("th_nhattan", "Đầu Cầu Nhật Tân – Phú Thượng (Võ Chí Công)", "Tây Hồ", 21.0848, 105.8155,
     ["BIKE", "EXPRESS"], "Tránh sát Lotte Mall Tây Hồ (>800m về phía Bắc), chuyên Bike đi Nội Bài/Đông Anh & về phố."),
    ("th_cvnuoc", "Công Viên Nước Hồ Tây – Trịnh Công Sơn", "Tây Hồ", 21.0735, 105.8185,
     ["BIKE"], "Thoáng mát, ít quán Food giờ trưa; mạnh khách du lịch/cư dân quanh hồ gọi Bike đi trung tâm."),
    ("th_auco", "Đê Âu Cơ – Tứ Liên / Nhật Tân Ngoài Đê", "Tây Hồ", 21.0692, 105.8335,
     ["EXPRESS", "BIKE"], "Ít quán ăn nhanh, chuyên Express nhà vườn/kho hàng & Bike xuống Yên Phụ – Hoàn Kiếm."),

    # --- THANH XUAN (3) ---
    ("tx_cvthanhxuan", "Công Viên Thanh Xuân (Mặt Khuất Duy Tiến)", "Thanh Xuân", 20.9998, 105.7972,
     ["BIKE", "EXPRESS"], "Đứng sát mép công viên mặt Khuất Duy Tiến/Lê Văn Lương (né sát Big C); cân bằng tốt giữa có đơn và bớt Food."),
    ("tx_hadinh", "Nguyễn Xiển – Cụm Văn Phòng Hạ Đình", "Thanh Xuân", 20.9855, 105.8062,
     ["EXPRESS", "BIKE"], "Bám trục Vành đai 3 tránh chui vào Triều Khúc/Khương Đình; nhiều Express kho & Bike sang Hà Đông/Mỹ Đình."),
    ("tx_letrongtan_tx", "Bảo Tàng PK-KQ – Trường Chinh (Mặt Ngoài)", "Thanh Xuân", 20.9995, 105.8295,
     ["BIKE"], "Bám mặt ngoài Trường Chinh/Lê Trọng Tấn tránh Vương Thừa Vũ & Artemis; ăn khách bệnh viện Đại Học Y/Bạch Mai."),

    # --- BA DINH (3) ---
    ("bd_langbac", "Trục Hùng Vương – Hoàng Diệu (Quanh Lăng Bác)", "Ba Đình", 21.0365, 105.8365,
     ["BIKE"], "Khu hành chính cực sạch Food giữa trung tâm Ba Đình; rất mạnh Bike khách công sở & du lịch."),
    ("bd_yenphu", "Đê Yên Phụ – Cửa Bắc (Rìa Ngoài)", "Ba Đình", 21.0468, 105.8452,
     ["BIKE", "EXPRESS"], "Bám trục đê tránh ngõ ăn uống Phó Đức Chính/Trúc Bạch; đón luồng Bike sang Long Biên & Tây Hồ."),
    ("bd_giangvo", "Triển Lãm Giảng Võ – Kim Mã (Né Lotte)", "Ba Đình", 21.0278, 105.8212,
     ["BIKE", "EXPRESS"], "Giữ cách Lotte Liễu Giai >900m, mạnh đơn cơ quan/khách sạn dọc Giảng Võ – Ngọc Khánh."),

    # --- HOAN KIEM (3) ---
    ("hk_gahn", "Cổng Ga Hà Nội (Lê Duẩn – Trần Hưng Đạo)", "Hoàn Kiếm", 21.0245, 105.8415,
     ["BIKE", "EXPRESS"], "Khách tàu xuống gọi Bike xa rất đều + gửi hàng nhanh; ít Food hơn hẳn Phố Cổ."),
    ("hk_bacco", "Vườn Hoa Bác Cổ – Trần Quang Khải (Ngoài Đê)", "Hoàn Kiếm", 21.0248, 105.8602,
     ["BIKE", "EXPRESS"], "Rìa Đông Hoàn Kiếm thoáng Food, ăn khách BV 108 / Nhà Hát Lớn & luồng xe qua cầu Chương Dương."),
    ("hk_chuongduong", "Chân Cầu Chương Dương – Bãi Đỗ Trần Nhật Duật", "Hoàn Kiếm", 21.0345, 105.8588,
     ["EXPRESS", "BIKE"], "Ngoài đê giảm 3 lần Food so với Hàng Buồm/Mã Mây; mạnh Express hàng buôn chợ Đồng Xuân & Bike sang Long Biên."),

    # --- HAI BA TRUNG (3) ---
    ("hbt_cvthongnhat", "Công Viên Thống Nhất (Cổng Trần Nhân Tông)", "Hai Bà Trưng", 21.0155, 105.8435,
     ["BIKE"], "Vành đai cây xanh tách khỏi ổ Food Phố Huế/Bà Triệu/Bách Khoa; mạnh khách đi bệnh viện & cơ quan."),
    ("hbt_bachmai", "Cổng BV Bạch Mai – Giải Phóng (Mặt Đường Lớn)", "Hai Bà Trưng", 21.0022, 105.8412,
     ["BIKE"], "Đứng sát mặt đường Giải Phóng (tránh lùi vào Phương Mai/Tạ Quang Bửu); khách viện về các quận & bến xe cực đều."),
    ("hbt_cangphaden", "Đê Nguyễn Khoái – Lãng Yên / Phà Đen", "Hai Bà Trưng", 21.0085, 105.8685,
     ["EXPRESS"], "Khu kho bến xe Lương Yên cũ & đê Nguyễn Khoái, tách xa ổ Times City (>1.3km về phía Bắc); mạnh Express."),

    # --- DONG DA (2) ---
    ("dd_hoangcau_ng", "Hồ Hoàng Cầu – Mặt Đường Đặng Tiến Đông Ngoài", "Đống Đa", 21.0155, 105.8225,
     ["BIKE", "EXPRESS"], "Quận Đống Đa dày Food toàn quận; mép hồ Hoàng Cầu thoáng hơn Thái Hà/Chùa Bộc, tiện chạy sang Ba Đình."),
    ("dd_duonglang", "Trục Đường Láng (Đoạn Yên Lãng – Cầu Cống Mọc)", "Đống Đa", 21.0085, 105.8125,
     ["BIKE", "EXPRESS"], "Bám mặt bờ sông Láng tránh ngõ Chùa Láng & Thái Thịnh; bắt nhanh Bike dọc sông sang Cầu Giấy/Thanh Xuân."),

    # --- LONG BIEN (5) ---
    ("lb_bxgialam", "Bến Xe Gia Lâm – Ngô Gia Khảm (Mặt Ngoài)", "Long Biên", 21.0472, 105.8785,
     ["BIKE", "EXPRESS"], "Sạch Food hơn nội thành rất nhiều; khách xe khách xuống đi nội thành + hàng nhà xe Express chạy liên tục."),
    ("lb_riverside", "KĐT Vinhomes Riverside – Chu Huy Mân", "Long Biên", 21.0468, 105.9152,
     ["BIKE", "EXPRESS"], "Cực sạch Food, cư dân biệt thự & văn phòng gọi Bike/Express qua cầu Vĩnh Tuy – Chương Dương rất thơm."),
    ("lb_daitu", "KCN Đài Tư / KCN Sài Đồng B (Nguyễn Văn Linh)", "Long Biên", 21.0315, 105.9145,
     ["EXPRESS"], "Ổ kho bãi, xưởng & chuyển phát nhanh QL5; gần như không có Food, né xa Aeon Long Biên (>1.5km)."),
    ("lb_vinhtuy_lb", "Chân Cầu Vĩnh Tuy Đầu Long Biên (Đàm Quang Trung)", "Long Biên", 21.0112, 105.8878,
     ["BIKE", "EXPRESS"], "Tránh sát Aeon Long Biên (>1.2km), cực sạch Food (`<10` quán/1km); đón đơn cầu Vĩnh Tuy 2 chiều."),
    ("lb_khaison", "KĐT Khai Sơn – Ngọc Thụy / Cầu Đông Trù", "Long Biên", 21.0615, 105.8745,
     ["BIKE", "EXPRESS"], "Rất ít Food, cư dân mới + kho bãi Ngọc Thụy gọi đơn sang phố & Đông Anh."),

    # --- HA DONG (4) ---
    ("hd_bxyennghia", "Bến Xe Yên Nghĩa (QL6 – Ba La)", "Hà Đông", 20.9502, 105.7445,
     ["BIKE", "EXPRESS"], "Cực sạch Food, mạnh Bike cuốc dài từ bến xe vào nội thành & gửi hàng nhà xe."),
    ("hd_duongnoi", "KĐT Dương Nội – Lê Trọng Tấn (Nam Cường)", "Hà Đông", 20.9788, 105.7465,
     ["BIKE", "EXPRESS"], "Đứng lệch về phía Nam cách Aeon Mall Hà Đông >1.1km; sạch Food, mạnh Bike đi Mỹ Đình/Thanh Xuân."),
    ("hd_vanphu", "KĐT Văn Phú – Vòng Xuyến Lê Trọng Tấn", "Hà Đông", 20.9612, 105.7642,
     ["BIKE", "EXPRESS"], "Đỡ Food hơn hẳn Mỗ Lao/Văn Quán/Hà Cầu; trục rộng dễ chạy ra Nguyễn Trãi & Tố Hữu."),
    ("hd_kienhung", "KĐT Kiến Hưng – Trục Cienco 5 (Phía Nam)", "Hà Đông", 20.9518, 105.7865,
     ["EXPRESS", "BIKE"], "Ít quán ăn nhanh, gần kho hàng & khu đô thị Thanh Hà/Mậu Lương, mạnh Express & Bike xa."),

    # --- THANH TRI / GIA LAM / HOAI DUC / DONG ANH (7) ---
    ("tt_noitiet", "BV Nội Tiết TW / KĐT Pháp Vân – Tứ Hiệp", "Thanh Trì", 20.9532, 105.8468,
     ["BIKE", "EXPRESS"], "Khách bệnh viện & cư dân Pháp Vân gọi Bike vào nội thành rất đều, ít Food."),
    ("tt_kcn_ngochoi", "KCN Ngọc Hồi – Văn Điển (QL1A)", "Thanh Trì", 20.9408, 105.8468,
     ["EXPRESS"], "Khu công nghiệp & kho chuyển phát phía Nam, chuyên hàng Express, gần như sạch bóng Food."),
    ("gl_oceanpark_gate", "Cổng Ocean Park 1 (Mặt Lý Thánh Tông – Né Vincom)", "Gia Lâm", 21.0055, 105.9482,
     ["BIKE", "EXPRESS"], "Đứng cổng ngoài Lý Thánh Tông tách khỏi cụm Vincom/Sapphire bên trong; cuốc Bike về phố rất dài."),
    ("gl_ninhhiep", "Cụm Kho Ninh Hiệp / Ga Yên Viên", "Gia Lâm", 21.0795, 105.9325,
     ["EXPRESS"], "Chợ vải & tổng kho hàng lớn phía Đông Bắc, cực ít Food, chuyên Express."),
    ("hd_ankhanh", "KĐT An Khánh – Thiên Đường Bảo Sơn (ĐL Thăng Long)", "Hoài Đức", 21.0028, 105.7225,
     ["BIKE", "EXPRESS"], "Đứng dọc gom Đại lộ Thăng Long, gần như trống Food, khách đi vào Mỹ Đình/Cầu Giấy toàn cuốc to."),
    ("hd_van_canh", "KĐT Vân Canh – Đường 3.5 (Hoài Đức)", "Hoài Đức", 21.0315, 105.7345,
     ["EXPRESS", "BIKE"], "Sạch bóng Food, kết nối nhanh Mỹ Đình & Nhổn, nhiều kho hàng nhỏ."),
    ("da_vinhngoc", "Đầu Bắc Cầu Nhật Tân – Vĩnh Ngọc / Đông Anh", "Đông Anh", 21.1045, 105.8255,
     ["BIKE", "EXPRESS"], "Trống Food, đón luồng khách sang nội thành & Nội Bài."),
]

# Curated major TTTM + Mega-Food Blast Zones (red danger rings on map)
# Format: (id, name, district, lat, lng, radiusM, kind)
CURATED_RED_ZONES = [
    ("rz_times", "Times City / Park Hill (458 Minh Khai)", "Hai Bà Trưng", 20.9949, 105.8685, 750, "TTTM"),
    ("rz_royal", "Vincom Royal City (72A Nguyễn Trãi)", "Thanh Xuân", 21.0028, 105.8152, 700, "TTTM"),
    ("rz_vc_batrieu", "Vincom Center Bà Triệu (191 Bà Triệu)", "Hai Bà Trưng", 21.0112, 105.8498, 650, "TTTM"),
    ("rz_vc_nct", "Vincom Nguyễn Chí Thanh (54A NCT)", "Đống Đa", 21.0235, 105.8092, 650, "TTTM"),
    ("rz_vc_tdh", "Vincom Trần Duy Hưng (119 TDH)", "Cầu Giấy", 21.0068, 105.7955, 650, "TTTM"),
    ("rz_bigc_tl", "GO! Thăng Long / Big C (222 TDH)", "Cầu Giấy", 21.0065, 105.7932, 650, "TTTM"),
    ("rz_lotte_west", "Lotte Mall West Lake (272 Võ Chí Công)", "Tây Hồ", 21.0765, 105.8135, 700, "TTTM"),
    ("rz_lotte_lg", "Lotte Center / Metropolis (54 Liễu Giai)", "Ba Đình", 21.0318, 105.8125, 650, "TTTM"),
    ("rz_aeon_lb", "Aeon Mall Long Biên (27 Cổ Linh)", "Long Biên", 21.0268, 105.8992, 750, "TTTM"),
    ("rz_aeon_hd", "Aeon Mall Hà Đông (Dương Nội)", "Hà Đông", 20.9898, 105.7518, 750, "TTTM"),
    ("rz_iph", "IPH / The Loop (241 Xuân Thủy)", "Cầu Giấy", 21.0365, 105.7822, 650, "TTTM"),
    ("rz_keangnam", "Keangnam Landmark 72 / The Garden", "Nam Từ Liêm", 21.0168, 105.7838, 700, "TTTM"),
    ("rz_thegarden", "The Garden / The Manor Mễ Trì", "Nam Từ Liêm", 21.0145, 105.7768, 600, "TTTM"),
    ("rz_vc_skylake", "Vincom Skylake (Phạm Hùng)", "Nam Từ Liêm", 21.0195, 105.7805, 600, "TTTM"),
    ("rz_vc_smart", "Vincom Mega Mall Smart City", "Nam Từ Liêm", 21.0045, 105.7388, 650, "TTTM"),
    ("rz_vc_ocean", "Vincom Mega Mall Ocean Park", "Gia Lâm", 20.9968, 105.9465, 700, "TTTM"),
    ("rz_vc_btl", "Vincom Plaza Bắc Từ Liêm (234 PVĐ)", "Bắc Từ Liêm", 21.0528, 105.7805, 600, "TTTM"),
    ("rz_tasco", "Tasco Mall / Savico Long Biên", "Long Biên", 21.0508, 105.8942, 650, "TTTM"),
    ("rz_discovery", "Discovery Complex (302 Cầu Giấy)", "Cầu Giấy", 21.0355, 105.7945, 600, "TTTM"),
    ("rz_lotte_dd", "Lotte Mart / Mipec Tây Sơn (229 Tây Sơn)", "Đống Đa", 21.0058, 105.8235, 600, "TTTM"),
    ("rz_artemis", "Artemis (3 Lê Trọng Tấn)", "Thanh Xuân", 21.0005, 105.8282, 550, "TTTM"),
    ("rz_hoguom_hd", "Hồ Gươm Plaza / MAC Plaza (110 Trần Phú)", "Hà Đông", 20.9785, 105.7862, 600, "TTTM"),
    ("rz_trangtien", "Tràng Tiền Plaza / Phố Đi Bộ Hồ Gươm", "Hoàn Kiếm", 21.0248, 105.8535, 600, "TTTM"),
    ("rz_thezei", "The Zei / Hàm Nghi – Mỹ Đình", "Nam Từ Liêm", 21.0332, 105.7668, 550, "TTTM"),
    ("rz_mipec_lb", "Mipec Long Biên (2 Long Biên II)", "Long Biên", 21.0445, 105.8662, 550, "TTTM"),
    # Mega Food Hubs (Non-TTTM but extreme Food density)
    ("rz_phoco", "Ổ Food Phố Cổ (Hàng Buồm – Tạ Hiện – Hàng Bông)", "Hoàn Kiếm", 21.0342, 105.8515, 750, "FOOD"),
    ("rz_bachkhoa", "Ổ Food Bách Khoa – Tạ Quang Bửu – Lê Thanh Nghị", "Hai Bà Trưng", 21.0038, 105.8478, 700, "FOOD"),
    ("rz_chualang", "Ổ Food Chùa Láng – Nguyễn Chí Thanh", "Đống Đa", 21.0242, 105.8042, 650, "FOOD"),
    ("rz_thaiha", "Ổ Food Thái Hà – Chùa Bộc – Xã Đàn", "Đống Đa", 21.0108, 105.8265, 700, "FOOD"),
    ("rz_nhaxanh", "Ổ Food Chợ Nhà Xanh – Phan Văn Trường – Tô Hiệu", "Cầu Giấy", 21.0398, 105.7865, 700, "FOOD"),
    ("rz_hh_linhdam", "Ổ Food HH Linh Đàm (110 quán / 500m)", "Hoàng Mai", 20.9642, 105.8260, 650, "FOOD"),
    ("rz_tanmai", "Ổ Food Tân Mai – Đền Lừ – Trương Định", "Hoàng Mai", 20.9855, 105.8515, 700, "FOOD"),
    ("rz_giapbat", "Ổ Food Giáp Bát – Kim Đồng – Định Công", "Hoàng Mai", 20.9808, 105.8415, 650, "FOOD"),
    ("rz_trieukhuc", "Ổ Food Triều Khúc – Chợ Phùng Khoang", "Thanh Xuân", 20.9845, 105.7965, 650, "FOOD"),
    ("rz_hotungmau", "Ổ Food Hồ Tùng Mậu – ĐH Thương Mại", "Cầu Giấy", 21.0372, 105.7745, 650, "FOOD"),
    ("rz_ngatuso", "Ổ Food Ngã Tư Sở – Khương Trung – Thượng Đình", "Thanh Xuân", 21.0018, 105.8205, 650, "FOOD"),
    ("rz_trunghoa", "Ổ Food Trung Hòa – Nhân Chính – Hoàng Đạo Thúy", "Cầu Giấy", 21.0085, 105.8035, 650, "FOOD"),
    ("rz_doican", "Ổ Food Đội Cấn – Ngọc Hà – Kim Mã", "Ba Đình", 21.0355, 105.8235, 600, "FOOD"),
    ("rz_conhue", "Ổ Food Cổ Nhuế – Học Viện Tài Chính", "Bắc Từ Liêm", 21.0635, 105.7745, 600, "FOOD"),
    ("rz_vanquan", "Ổ Food Văn Quán – Mỗ Lao – Ao Sen", "Hà Đông", 20.9765, 105.7905, 650, "FOOD"),
]


def haversine_km(lat1, lng1, lat2, lng2):
    r = 6371.0
    dlat = math.radians(lat2 - lat1)
    dlng = math.radians(lng2 - lng1)
    a = (
        math.sin(dlat / 2.0) ** 2
        + math.cos(math.radians(lat1))
        * math.cos(math.radians(lat2))
        * math.sin(dlng / 2.0) ** 2
    )
    return 2.0 * r * math.asin(math.sqrt(a))


def load_merchants():
    if not os.path.exists(ZLIB_PATH):
        raise FileNotFoundError(f"Missing {ZLIB_PATH}")
    raw = zlib.decompress(open(ZLIB_PATH, "rb").read()).decode("utf-8", "ignore")
    lines = raw.splitlines()
    hdr = lines[0].split("\t")
    n_merch = int(hdr[1])
    merch = []
    for line in lines[1 : 1 + n_merch]:
        p = line.split("\t")
        if len(p) < 5:
            continue
        try:
            lat = float(p[0])
            lng = float(p[1])
            orders = int(p[2]) if p[2].isdigit() else 0
            flags = int(p[3]) if p[3].isdigit() else 0
            name = p[4].strip()
        except ValueError:
            continue
        if LAT_MIN <= lat <= LAT_MAX and LNG_MIN <= lng <= LNG_MAX:
            merch.append((lat, lng, orders, flags, name))
    return merch, n_merch


def build_grid(merch):
    rows = int(math.ceil((LAT_MAX - LAT_MIN) / GRID_STEP))
    cols = int(math.ceil((LNG_MAX - LNG_MIN) / GRID_STEP))
    buckets = defaultdict(lambda: [0, 0, 0])  # [count, hot2k, mall]
    for lat, lng, orders, flags, _ in merch:
        r = int((lat - LAT_MIN) / GRID_STEP)
        c = int((lng - LNG_MIN) / GRID_STEP)
        if 0 <= r < rows and 0 <= c < cols:
            b = buckets[(r, c)]
            b[0] += 1
            if orders >= 2000:
                b[1] += 1
            if flags & 1:
                b[2] += 1
    flat = []
    for (r, c), vals in sorted(buckets.items()):
        flat.extend([r, c, vals[0], vals[1], vals[2]])
    return {
        "latMin": LAT_MIN,
        "lngMin": LNG_MIN,
        "step": GRID_STEP,
        "rows": rows,
        "cols": cols,
        "stride": 5,
        "cells": flat,
    }


def query_exact_metrics(lat, lng, merch):
    c05 = c10 = c15 = hot10 = mall10 = 0
    threats = []
    for mlat, mlng, ordc, flg, mname in merch:
        if abs(mlat - lat) > 0.018 or abs(mlng - lng) > 0.018:
            continue
        d = haversine_km(lat, lng, mlat, mlng)
        if d <= 1.5:
            c15 += 1
            if d <= 1.0:
                c10 += 1
                if ordc >= 2000:
                    hot10 += 1
                if flg & 1:
                    mall10 += 1
                if d <= 0.5:
                    c05 += 1
                if ordc >= 600 or (flg & 1):
                    threats.append((ordc + (3000 if (flg & 1) else 0), ordc, int(round(d * 1000)), mname))
    threats.sort(reverse=True)
    top_threats = []
    seen_names = set()
    for _, ordc, dist_m, mname in threats:
        short_n = mname[:38]
        if short_n in seen_names:
            continue
        seen_names.add(short_n)
        top_threats.append(f"{short_n} ({ordc}đ, {dist_m}m)" if ordc > 0 else f"{short_n} (TTTM, {dist_m}m)")
        if len(top_threats) >= 2:
            break
    return c05, c10, c15, hot10, mall10, top_threats


def compute_clean_score(c05, c10, hot10, mall10, nearest_mall_km):
    # Higher is cleaner (0..100). Heavily penalizes nearby mall/basement booths & <=500m food density.
    penalty = (
        c05 * 0.65
        + c10 * 0.22
        + hot10 * 2.4
        + min(mall10, 30) * 1.6
    )
    if nearest_mall_km < 0.65:
        penalty += (0.65 - nearest_mall_km) * 35.0
    score = int(round(max(5.0, min(99.0, 100.0 - penalty))))
    return score


def build_red_zones(merch):
    out = []
    for rz_id, name, dist, lat, lng, rad_m, kind in CURATED_RED_ZONES:
        c05, c10, c15, hot10, mall10, _ = query_exact_metrics(lat, lng, merch)
        out.append({
            "id": rz_id,
            "name": name,
            "district": dist,
            "lat": round(lat, 5),
            "lng": round(lng, 5),
            "r": rad_m,
            "kind": kind,
            "c05": c05,
            "c10": c10,
            "hot10": hot10,
            "mall10": mall10,
        })
    return out


def build_hubs(merch, red_zones):
    tttm_zones = [rz for rz in red_zones if rz["kind"] == "TTTM"]
    out = []
    for hid, name, dist, lat, lng, base_tags, tip in CURATED_HUBS:
        c05, c10, c15, hot10, mall10, top_threats = query_exact_metrics(lat, lng, merch)
        nearest_m_km = 99.0
        nearest_m_name = ""
        for rz in tttm_zones:
            dk = haversine_km(lat, lng, rz["lat"], rz["lng"])
            if dk < nearest_m_km:
                nearest_m_km = dk
                nearest_m_name = rz["name"].split("(")[0].strip()
        score = compute_clean_score(c05, c10, hot10, mall10, nearest_m_km)
        tags = list(base_tags)
        if c10 <= 85 and mall10 <= 2 and nearest_m_km >= 0.7 and "MO_3_DON" not in tags:
            tags.append("MO_3_DON")
        out.append({
            "id": hid,
            "name": name,
            "district": dist,
            "lat": round(lat, 5),
            "lng": round(lng, 5),
            "tags": tags,
            "c05": c05,
            "c10": c10,
            "c15": c15,
            "hot10": hot10,
            "mall10": mall10,
            "score": score,
            "nearMallKm": round(nearest_m_km, 2),
            "nearMall": nearest_m_name,
            "threats": top_threats,
            "tip": tip,
        })
    out.sort(key=lambda x: (-x["score"], x["c10"]))
    return out


def main():
    merch, total_raw = load_merchants()
    grid = build_grid(merch)
    red_zones = build_red_zones(merch)
    hubs = build_hubs(merch, red_zones)

    payload = {
        "version": "1.1",
        "updatedAt": datetime.now().strftime("%d/%m/%Y"),
        "sourceMerchants": total_raw,
        "coreMerchants": len(merch),
        "grid": grid,
        "hubs": hubs,
        "redZones": red_zones,
    }

    js_body = (
        "// Auto-generated from Resources/hanoi_food_index.zlib by scripts/build_food_radar_data.py\n"
        "(function (root) {\n"
        "  'use strict';\n"
        "  root.HANOI_FOOD_RADAR_DATA = "
        + json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
        + ";\n"
        "})(typeof window !== 'undefined' ? window : globalThis);\n"
    )

    with open(OUT_JS_PATH, "w", encoding="utf-8") as f:
        f.write(js_body)

    size_kb = os.path.getsize(OUT_JS_PATH) / 1024.0
    n_cells = len(grid["cells"]) // grid["stride"]
    print(f"Generated {OUT_JS_PATH} ({size_kb:.1f} KB)")
    print(f"  Core merchants: {len(merch)}/{total_raw} | Non-empty 250m cells: {n_cells}")
    print(f"  Safe Hubs: {len(hubs)} | Red Zones: {len(red_zones)}")

    # Self-checks
    assert size_kb < 120.0, f"Output too large: {size_kb:.1f} KB"
    assert len(merch) > 15000, "Too few merchants parsed"
    hub_by_id = {h["id"]: h for h in hubs}
    rz_by_id = {r["id"]: r for r in red_zones}

    assert hub_by_id["hm_gamuda"]["c10"] < 50, f"Gamuda expected <50, got {hub_by_id['hm_gamuda']['c10']}"
    assert hub_by_id["hm_nuocngam"]["c10"] < 70, f"Nuoc Ngam expected <70, got {hub_by_id['hm_nuocngam']['c10']}"
    assert rz_by_id["rz_times"]["c10"] > 400, f"Times City expected >400, got {rz_by_id['rz_times']['c10']}"
    assert hub_by_id["ntl_svd_mydinh"]["c10"] < rz_by_id["rz_iph"]["c10"], "SVD My Dinh must be cleaner than IPH"

    print("\nTop 10 cleanest Bike/Express hubs across Hanoi:")
    for h in hubs[:10]:
        print(
            f"  [{h['score']:2d}] {h['name']:<44} ({h['district']:<12}) | <=0.5k:{h['c05']:2d} <=1k:{h['c10']:3d} mall:{h['mall10']:2d} tags={h['tags']}"
        )
    print("\nTop 5 densest Red Zones:")
    for r in sorted(red_zones, key=lambda x: -x["c10"])[:5]:
        print(
            f"  {r['name']:<48} ({r['kind']}) | <=0.5k:{r['c05']:3d} <=1k:{r['c10']:3d} mall:{r['mall10']:3d}"
        )
    print("\nAll sanity checks PASSED.")


if __name__ == "__main__":
    main()
