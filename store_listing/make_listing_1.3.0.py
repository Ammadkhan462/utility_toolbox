"""Builds listings_1.3.0.json from listings_1.2.0.json.

Changes per language: tool count 45 -> 53, a new short description, and a
"New in 1.3" section inserted before the first emoji section of the full
description. Fails if any text breaks Play's limits (short 80, full 4000).

    python store_listing/make_listing_1.3.0.py
"""
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))

SHORT = {
    "en-US": "PDF reader & scanner, QR, passport photo, translator. 53 tools, fast & private.",
    "ar": "قارئ وماسح PDF، QR، صور جواز السفر ومترجم. 53 أداة سريعة وخاصة",
    "bn-BD": "PDF রিডার ও স্ক্যানার, QR, পাসপোর্ট ছবি, অনুবাদ। ৫৩টি টুল, দ্রুত ও নিরাপদ",
    "de-DE": "PDF-Reader & Scanner, QR, Passfoto, Übersetzer. 53 Tools, schnell & privat.",
    "es-419": "Lector y escáner PDF, QR, foto de pasaporte, traductor. 53 herramientas.",
    "fr-FR": "Lecteur et scanner PDF, QR, photo d'identité, traducteur. 53 outils, rapide.",
    "hi-IN": "PDF रीडर और स्कैनर, QR, पासपोर्ट फ़ोटो, अनुवाद। 53 टूल, तेज़ और सुरक्षित।",
    "id": "Pembaca & pemindai PDF, QR, pas foto, penerjemah. 53 alat, cepat & privat.",
    "pt-BR": "Leitor e scanner de PDF, QR, foto de documento, tradutor. 53 ferramentas.",
    "ru-RU": "PDF-читалка и сканер, QR, фото на документы, переводчик. 53 инструмента",
    "tr-TR": "PDF okuyucu ve tarayıcı, QR, vesikalık foto, çeviri. 53 araç, hızlı ve gizli.",
    "ur": "PDF ریڈر اور اسکینر، QR، پاسپورٹ تصویر، ترجمہ۔ 53 ٹولز، تیز اور محفوظ",
}

NEW = {
    "en-US": """✨ NEW IN 1.3
• PDF Reader – open PDFs from WhatsApp or Downloads, search, night mode, read aloud
• Passport & ID Photo – country sizes, white background, print sheet
• Compress to exact size – 20, 50 or 100 KB for online forms (SSC, IBPS, PPSC…)
• ID Card Scanner, Camera Translate, Magnifier, Sound Meter, Balance & SIM Codes
• Home-screen widget, plus Flashlight and Scan tiles""",
    "ar": """✨ جديد في الإصدار 1.3
• قارئ PDF – افتح ملفات PDF من واتساب أو التنزيلات، وابحث، ووضع ليلي، وقراءة بصوت عالٍ
• صور جواز السفر والهوية – مقاسات الدول، خلفية بيضاء، ورقة طباعة
• ضغط إلى حجم محدد – 20 أو 50 أو 100 كيلوبايت للنماذج الإلكترونية
• ماسح بطاقة الهوية، ترجمة الكاميرا، عدسة مكبّرة، مقياس الصوت، الرصيد وأكواد الشريحة
• أداة للشاشة الرئيسية وزرّا الكشاف والمسح في الإعدادات السريعة""",
    "bn-BD": """✨ ১.৩-এ নতুন
• PDF রিডার – হোয়াটসঅ্যাপ বা ডাউনলোডস থেকে PDF খুলুন, খুঁজুন, নাইট মোড, জোরে পড়ে শোনা
• পাসপোর্ট ও আইডি ছবি – দেশের মাপ, সাদা ব্যাকগ্রাউন্ড, প্রিন্ট শিট
• নির্দিষ্ট সাইজে কম্প্রেস – অনলাইন ফর্মের জন্য ২০, ৫০ বা ১০০ KB (টেলিটক ইত্যাদি)
• আইডি কার্ড স্ক্যানার, ক্যামেরা অনুবাদ, ম্যাগনিফায়ার, সাউন্ড মিটার, ব্যালেন্স ও সিম কোড
• হোম-স্ক্রিন উইজেট এবং টর্চ ও স্ক্যান টাইল""",
    "de-DE": """✨ NEU IN 1.3
• PDF-Reader – PDFs aus WhatsApp oder Downloads öffnen, suchen, Nachtmodus, Vorlesen
• Pass- & Ausweisfoto – Ländergrößen, weißer Hintergrund, Druckbogen
• Auf genaue Größe komprimieren – 20, 50 oder 100 KB für Online-Formulare
• Ausweis-Scanner, Kamera-Übersetzer, Lupe, Schallpegelmesser, Guthaben & SIM-Codes
• Startbildschirm-Widget sowie Taschenlampen- und Scan-Kachel""",
    "es-419": """✨ NUEVO EN 1.3
• Lector de PDF – abre PDF de WhatsApp o Descargas, busca, modo nocturno, lectura en voz alta
• Foto de pasaporte e identificación – tamaños por país, fondo blanco, hoja para imprimir
• Comprimir a tamaño exacto – 20, 50 o 100 KB para formularios en línea
• Escáner de identificación, Traductor de cámara, Lupa, Sonómetro, Saldo y códigos SIM
• Widget de inicio y accesos rápidos de Linterna y Escanear""",
    "fr-FR": """✨ NOUVEAU DANS 1.3
• Lecteur PDF – PDF de WhatsApp ou Téléchargements, recherche, mode nuit, lecture audio
• Photo d'identité – formats par pays, fond blanc, planche à imprimer
• Compression au poids exact – 20, 50 ou 100 Ko pour formulaires
• Scanner de carte d'identité, Traduction par caméra, Loupe, Sonomètre, Solde et codes SIM
• Widget d'accueil et tuiles Lampe torche et Scan""",
    "hi-IN": """✨ 1.3 में नया
• PDF रीडर – WhatsApp या Downloads से PDF खोलें, खोजें, नाइट मोड, पढ़कर सुनाएँ
• पासपोर्ट और ID फ़ोटो – देश के साइज़, सफ़ेद बैकग्राउंड, प्रिंट शीट
• सही साइज़ में कंप्रेस – SSC, IBPS, UPSC फ़ॉर्म के लिए 20, 50 या 100 KB
• ID कार्ड स्कैनर, कैमरा अनुवाद, मैग्निफ़ायर, साउंड मीटर, बैलेंस और सिम कोड
• होम-स्क्रीन विजेट और टॉर्च व स्कैन टाइल""",
    "id": """✨ BARU DI 1.3
• Pembaca PDF – buka PDF dari WhatsApp atau Unduhan, cari teks, mode malam, bacakan
• Pas Foto Paspor & KTP – ukuran per negara, latar putih, lembar cetak
• Kompres ke ukuran pasti – 20, 50 atau 100 KB untuk formulir online (CPNS dan lainnya)
• Pemindai KTP, Terjemahan Kamera, Kaca Pembesar, Pengukur Suara, Cek Pulsa & Kode SIM
• Widget layar utama serta ubin Senter dan Pindai""",
    "pt-BR": """✨ NOVO NA 1.3
• Leitor de PDF – abra PDFs do WhatsApp ou Downloads, pesquise, modo noturno, leitura em voz alta
• Foto de passaporte e documento – tamanhos por país, fundo branco, folha para impressão
• Comprimir para tamanho exato – 20, 50 ou 100 KB para formulários online
• Scanner de documento, Tradutor de câmera, Lupa, Medidor de Som, Saldo e códigos SIM
• Widget na tela inicial e blocos de Lanterna e Escanear""",
    "ru-RU": """✨ НОВОЕ В 1.3
• PDF-читалка – открывайте PDF из WhatsApp или Загрузок, поиск, ночной режим, чтение вслух
• Фото на паспорт и документы – размеры по странам, белый фон, лист для печати
• Сжатие до точного размера – 20, 50 или 100 КБ для онлайн-форм
• Сканер удостоверений, Перевод с камеры, Лупа, Шумомер, Баланс и коды SIM
• Виджет на главный экран и плитки «Фонарик» и «Скан»""",
    "tr-TR": """✨ 1.3'TE YENİ
• PDF Okuyucu – WhatsApp veya İndirilenler'den PDF açın, arayın, gece modu, sesli okuma
• Vesikalık ve Pasaport Fotoğrafı – ülke ölçüleri, beyaz arka plan, baskı sayfası
• Tam boyuta sıkıştırma – online formlar için 20, 50 veya 100 KB
• Kimlik Kartı Tarayıcı, Kamera Çeviri, Büyüteç, Ses Ölçer, Bakiye ve SIM Kodları
• Ana ekran widget'ı ile El feneri ve Tara kutucukları""",
    "ur": """✨ 1.3 میں نیا
• PDF ریڈر – واٹس ایپ یا ڈاؤن لوڈز سے PDF کھولیں، تلاش کریں، نائٹ موڈ، بلند آواز میں پڑھیں
• پاسپورٹ اور شناختی کارڈ تصویر – ملکوں کے سائز، سفید بیک گراؤنڈ، پرنٹ شیٹ
• درست سائز میں کمپریس – آن لائن فارم کے لیے 20، 50 یا 100 KB (PPSC وغیرہ)
• شناختی کارڈ اسکینر، کیمرہ ترجمہ، میگنیفائر، ساؤنڈ میٹر، بیلنس اور سم کوڈز
• ہوم اسکرین ویجیٹ اور ٹارچ و اسکین ٹائلز""",
}


def main():
    src = json.load(open(os.path.join(HERE, "listings_1.2.0.json"), encoding="utf-8"))
    out, problems = {}, []
    for lang, v in src.items():
        full = v["full"].replace("৪৫", "৫৩").replace("45", "53")
        lines = full.split("\n")
        # first section heading: a line that starts with an emoji (non-ASCII, not a bullet)
        at = next(i for i, ln in enumerate(lines)
                  if ln and ord(ln[0]) > 0x2000 and not ln.startswith("•"))
        lines[at:at] = NEW[lang].split("\n") + [""]
        full = "\n".join(lines)
        out[lang] = {"title": v["title"], "short": SHORT[lang], "full": full}
        if len(SHORT[lang]) > 80:
            problems.append(f"{lang} short {len(SHORT[lang])}")
        if len(full) > 4000:
            problems.append(f"{lang} full {len(full)}")
        if re.search(r"\b45\b|৪৫", full + SHORT[lang]):
            problems.append(f"{lang} still says 45")
        print(f"{lang:7} short {len(SHORT[lang]):3}  full {len(full):4}  inserted before: {lines[at + len(NEW[lang].split(chr(10))) + 1][:30]}")
    json.dump(out, open(os.path.join(HERE, "listings_1.3.0.json"), "w", encoding="utf-8"),
              ensure_ascii=False, indent=1)
    if problems:
        raise SystemExit("Limits broken: " + ", ".join(problems))


if __name__ == "__main__":
    main()
