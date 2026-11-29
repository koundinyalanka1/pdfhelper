#!/usr/bin/env python3
"""Generate synthetic multilingual + DocHelper Rust-tool SFT training and
validation JSONL datasets for fine-tuning Gemma 4 E2B.

Output format (per JSONL line):
  {
    "category": "multilingual_chat" | "summarize" | "word_edit" | ...,
    "language": "en" | "te" | "hi" | "ta" | "es" | "fr" | "de" | "ar" | ...,
    "tools": [...],       # OpenAI/HF tool declarations matching tool_schemas.py
    "messages": [...]     # system, user, assistant (with tool_calls), tool, assistant
  }

Works identically on Windows (defaults to A:\\dochelper_ai\\data) and macOS/Linux
(defaults to ~/dochelper_ai/data).
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import random
import sys
from pathlib import Path

from tool_schemas import ALL_TOOLS, DOC_TOOLS, SYSTEM_PROMPT


def default_work_dir() -> Path:
    env_dir = os.environ.get("DOCHELPER_AI_DIR")
    if env_dir:
        return Path(env_dir)
    if platform.system() == "Windows" and Path("A:/").exists():
        return Path("A:/dochelper_ai")
    return Path.home() / "dochelper_ai"


def make_example(
    category: str,
    language: str,
    messages: list[dict],
    tools: list[dict] | None = None,
) -> dict:
    full_messages = [{"role": "system", "content": SYSTEM_PROMPT}] + messages
    return {
        "category": category,
        "language": language,
        "tools": DOC_TOOLS if tools is None else tools,
        "messages": full_messages,
    }


def tool_call(name: str, arguments: dict) -> dict:
    return {
        "role": "assistant",
        "content": "",
        "tool_calls": [
            {
                "type": "function",
                "function": {"name": name, "arguments": arguments},
            }
        ],
    }


def tool_response(name: str, response: dict) -> dict:
    return {
        "role": "tool",
        "name": name,
        "content": json.dumps(response, ensure_ascii=False),
    }


# ---------------------------------------------------------------------------
# 1. Multilingual conversation (no tool calls — preserves general chat!)
# ---------------------------------------------------------------------------

MULTILINGUAL_CHAT_SEEDS: list[tuple[str, str, str]] = [
    ("en", "Hi! What can you help me with in DocHelper?",
     "Hello! I'm DocHelper AI. I can chat in multiple languages, summarize or search your PDF, Word, Excel, PowerPoint, text, and ZIP files, edit or convert documents using the built-in Rust engines, and search the web when web search is enabled. What would you like to do?"),
    ("en", "Can you explain the difference between .docx and .odt?",
     "`.docx` is Microsoft Word's Open XML document format, while `.odt` is the OpenDocument Text format used by LibreOffice and OpenOffice. Both are ZIP packages containing XML, and DocHelper can open and edit both in place without losing untouched formatting."),
    ("en", "Give me 3 tips for organizing invoices on my phone.",
     "1. Name files consistently with date and vendor, like `2026-11-Acme-Invoice.pdf`.\n2. Keep monthly totals in a single `.xlsx` sheet using `=SUM(...)` formulas.\n3. Compress large scanned PDFs or bundle monthly receipts into a single `.zip` archive before sharing."),
    ("te", "నమస్కారం! మీరు నాకు ఏ విధంగా సహాయం చేయగలరు?",
     "నమస్కారం! నేను DocHelper AI. నేను తెలుగు, హిందీ, ఇంగ్లీష్ మరియు ఇతర భాషల్లో మాట్లాడగలను. మీ PDF, Word, Excel, PowerPoint, టెక్స్ట్ మరియు ZIP ఫైళ్లను చదవడం, సారాంశం రాయడం, సవరించడం (edit చేయడం), అలాగే అవసరమైతే ఇంటర్నెట్‌లో సమాచారం వెతకడం చేయగలను. ఈరోజు మీకు ఏ సహాయం కావాలి?"),
    ("te", "ధన్యవాదాలు, నా ఆఫీస్ లెటర్‌ను ఎలా ప్రొఫెషనల్‌గా రాయాలి?",
     "ప్రొఫెషనల్ ఆఫీస్ లెటర్ కోసం:\n1. స్పష్టమైన విషయం (Subject) రాయండి.\n2. మర్యాదపూర్వకమైన ప్రారంభం మరియు సంక్షిప్తమైన ప్రధాన అంశాలను ఉంచండి.\n3. చివరలో స్పష్టమైన తదుపరి చర్య (next step) మరియు మీ సంతకం చేర్చండి.\nమీరు కోరుకుంటే నేను మీ కోసం కొత్త Word డాక్యుమెంట్ (.docx) కూడా తయారు చేయగలను."),
    ("te", "ఎక్సెల్ లో మొత్తం (total) లెక్కించడానికి ఏ ఫార్ములా వాడాలి?",
     "ఎక్సెల్‌లో సంఖ్యల మొత్తం లెక్కించడానికి `=SUM(A1:A10)` ఫార్ములాను వాడండి. సగటు కోసం `=AVERAGE(A1:A10)` వాడవచ్చు. మీ స్ప్రెడ్‌షీట్ ఫైల్ పేరు చెబితే నేను నేరుగా ఆ ఫార్ములాను అందులో వేయగలను."),
    ("hi", "नमस्ते! आप क्या-क्या कर सकते हैं?",
     "नमस्ते! मैं DocHelper AI हूँ। मैं हिंदी, तेलुगु, अंग्रेज़ी और कई अन्य भाषाओं में बातचीत कर सकता हूँ, आपके PDF, Word, Excel, PowerPoint, टेक्स्ट और ZIP फ़ाइलों का सारांश बना सकता हूँ, उन्हें एडिट या PDF में एक्सपोर्ट कर सकता हूँ, और वेब सर्च चालू होने पर इंटरनेट से जानकारी भी खोज सकता हूँ। बताइए, मैं आपकी क्या मदद करूँ?"),
    ("hi", "ऑफिस के लिए एक छोटा सा धन्यवाद ईमेल कैसे लिखें?",
     "विषय: आपके सहयोग के लिए धन्यवाद\n\nनमस्ते [नाम],\n\nआपके समय और सहयोग के लिए बहुत-बहुत धन्यवाद। आपके मार्गदर्शन से यह कार्य समय पर पूरा हो सका। यदि कोई और जानकारी चाहिए हो तो कृपया बताएं।\n\nसादर,\n[आपका नाम]"),
    ("hi", "Excel में प्रतिशत (percentage) निकालने का फॉर्मूला क्या है?",
     "Excel में प्रतिशत निकालने के लिए `=भाग/कुल` (जैसे `=B2/C2`) लिखें और सेल को Percentage फॉर्मेट में सेट करें। अगर आप चाहें तो मैं आपकी Excel शीट में यह फॉर्मूला जोड़ सकता हूँ।"),
    ("ta", "வணக்கம்! DocHelper AI என்ன செய்ய முடியும்?",
     "வணக்கம்! நான் DocHelper AI. நான் தமிழ், தெலுங்கு, இந்தி, ஆங்கிலம் உள்ளிட்ட பல மொழிகளில் உரையாட முடியும். உங்கள் PDF, Word, Excel, PowerPoint, உரை மற்றும் ZIP கோப்புகளை சுருக்கிச் சொல்லவும், திருத்தவும், PDF ஆக மாற்றவும், மேலும் இணையத் தேடல் இயக்கப்பட்டிருந்தால் தகவல்களைத் தேடவும் உதவ முடியும்."),
    ("ta", "ஒரு அலுவலகக் கடிதத்தை சுருக்கமாகவும் தெளிவாகவும் எழுதுவது எப்படி?",
     "1. தெளிவான தலைப்பு (Subject) எழுதுங்கள்.\n2. முதல் பத்திலேயே முக்கிய நோக்கத்தை குறிப்பிடுங்கள்.\n3. தேவையான விவரங்களை புள்ளிகளாக (bullet points) கொடுங்கள்.\n4. இறுதியில் நன்றியுடன் உங்கள் பெயர் மற்றும் தொடர்பு விவரங்களை சேருங்கள்."),
    ("es", "¡Hola! ¿Puedes ayudarme con mis documentos de oficina?",
     "¡Hola! Claro que sí. Puedo resumir, buscar, editar y convertir archivos PDF, Word, Excel, PowerPoint, texto y ZIP directamente en tu dispositivo, además de buscar información en internet si activas la búsqueda web. ¿Con qué archivo empezamos?"),
    ("es", "¿Cuál es la diferencia entre CSV y XLSX?",
     "Un archivo `.csv` guarda solo texto plano separado por comas (sin fórmulas ni estilos), mientras que `.xlsx` conserva múltiples hojas, fórmulas, formatos numéricos, colores y celdas combinadas."),
    ("fr", "Bonjour ! Comment puis-je organiser mes rapports PDF ?",
     "Bonjour ! Vous pouvez fusionner plusieurs rapports en un seul PDF, compresser les fichiers volumineux, ajouter des métadonnées ou protéger les documents sensibles par mot de passe. Dites-moi quels fichiers vous souhaitez traiter et je m'en occupe."),
    ("de", "Hallo! Kannst du mir bei Excel-Formeln helfen?",
     "Hallo! Ja, gerne. Ich kann Formeln wie `=SUM(B2:B20)`, `=VLOOKUP(...)` oder `=IF(...)` erklären und sie direkt über die DocHelper-Tabellenfunktion in deine `.xlsx`-Datei eintragen."),
    ("ar", "مرحباً! كيف يمكنك مساعدتي في مستنداتي؟",
     "مرحباً! أنا DocHelper AI. يمكنني تلخيص ملفات PDF وWord وExcel وPowerPoint والنصوص والملفات المضغوطة، وتعديلها أو تحويلها إلى PDF محلياً على جهازك، كما يمكنني البحث في الإنترنت عند تفعيل البحث."),
    ("ja", "こんにちは！このアプリで何ができますか？",
     "こんにちは！DocHelper AIです。PDF・Word・Excel・PowerPoint・テキスト・ZIPファイルの要約や検索、編集、PDF書き出しを端末上で実行できます。ウェブ検索が有効な場合はインターネット検索も可能です。何かお手伝いしましょうか？"),
    ("kn", "ನಮಸ್ಕಾರ! ನೀವು ನನ್ನ ಡಾಕ್ಯುಮೆಂಟ್‌ಗಳನ್ನು ಸಾರಾಂಶ ಮಾಡಬಹುದೇ?",
     "ನಮಸ್ಕಾರ! ಹೌದು, ನಾನು ನಿಮ್ಮ PDF, Word, Excel, PowerPoint ಮತ್ತು ಟೆಕ್ಸ್ಟ್ ಫೈಲ್‌ಗಳನ್ನು ಓದಿ ಕನ್ನಡದಲ್ಲಿ ಸ್ಪಷ್ಟವಾದ ಸಾರಾಂಶವನ್ನು ನೀಡಬಲ್ಲೆ. ಯಾವ ಫೈಲ್ ಅನ್ನು ತೆರೆಯಬೇಕು ಎಂದು ತಿಳಿಸಿ."),
    ("mr", "नमस्कार! तुम्ही माझी Excel फाईल एडिट करू शकता का?",
     "नमस्कार! होय, मी तुमच्या Excel (`.xlsx`, `.ods`, `.csv`) फाईल्स वाचू शकतो, सेल व फॉर्म्युले बदलू शकतो, नवीन ओळी जोडू शकतो आणि PDF मध्ये एक्सपोर्टही करू शकतो. कृपया फाईलचे नाव सांगा."),
]


# ---------------------------------------------------------------------------
# Sample corpora for synthetic document scenarios
# ---------------------------------------------------------------------------

PATHS = {
    "pdf": [
        "/storage/emulated/0/Download/Monthly_Rent_Agreement.pdf",
        "/storage/emulated/0/Documents/DocHelper/Q3_Financial_Report.pdf",
        "/storage/emulated/0/Download/Electricity_Bill_Nov2026.pdf",
        "/storage/emulated/0/Download/Tax_Invoice_4421.pdf",
        "/storage/emulated/0/Documents/Medical_Lab_Results.pdf",
        "/storage/emulated/0/Download/Project_Proposal_v2.pdf",
    ],
    "word": [
        "/storage/emulated/0/Documents/DocHelper/Leave_Application.docx",
        "/storage/emulated/0/Download/Client_Letter_Draft.docx",
        "/storage/emulated/0/Documents/Meeting_Minutes_Nov.odt",
        "/storage/emulated/0/Download/Service_Contract.docx",
        "/storage/emulated/0/Documents/School_Notice.docx",
    ],
    "sheet": [
        "/storage/emulated/0/Documents/DocHelper/Monthly_Budget_2026.xlsx",
        "/storage/emulated/0/Download/Shop_Inventory.xlsx",
        "/storage/emulated/0/Documents/GST_Invoices_Nov.xlsx",
        "/storage/emulated/0/Download/Attendance_Sheet.ods",
        "/storage/emulated/0/Download/Expenses_Q4.csv",
    ],
    "slides": [
        "/storage/emulated/0/Documents/DocHelper/Quarterly_Review.pptx",
        "/storage/emulated/0/Download/Sales_Pitch_2026.pptx",
        "/storage/emulated/0/Documents/Training_Deck.odp",
        "/storage/emulated/0/Download/Annual_Plan.pptx",
    ],
    "text": [
        "/storage/emulated/0/Documents/DocHelper/todo_notes.md",
        "/storage/emulated/0/Download/config.json",
        "/storage/emulated/0/Documents/server_log.txt",
        "/storage/emulated/0/Download/shopping_list.txt",
        "/storage/emulated/0/Documents/api_settings.json",
    ],
    "archive": [
        "/storage/emulated/0/Download/Nov_Receipts.zip",
        "/storage/emulated/0/Documents/Project_Backup.tar.gz",
        "/storage/emulated/0/Download/Tax_Documents_2026.zip",
    ],
}

DOC_SUMMARIES = [
    (
        "pdf",
        {
            "kind": "pdf",
            "page_count": 4,
            "title": "Q3 Financial Report",
            "text": (
                "[p. 1] Q3 2026 Financial Summary. Total revenue reached Rs. 48,50,000, "
                "up 14% year-over-year. Operating expenses were Rs. 31,20,000.\n"
                "[p. 2] Net profit stood at Rs. 17,30,000 (35.7% margin). Top growth came "
                "from wholesale hardware orders in Hyderabad and Bengaluru.\n"
                "[p. 3] Pending receivables total Rs. 4,10,000 across 6 clients, due by 15 December 2026.\n"
                "[p. 4] Action items: renew warehouse lease by 30 November and finalize Q4 GST filing."
            ),
        },
        {
            "en": (
                "Here is a concise summary of **Q3 Financial Report** (4 pages):\n"
                "- **Revenue:** Rs. 48,50,000 (+14% YoY); **Operating expenses:** Rs. 31,20,000\n"
                "- **Net profit:** Rs. 17,30,000 (35.7% margin), driven by wholesale orders in Hyderabad and Bengaluru\n"
                "- **Pending receivables:** Rs. 4,10,000 across 6 clients (due 15 December 2026)\n"
                "- **Key actions:** Renew the warehouse lease by 30 November and complete Q4 GST filing."
            ),
            "te": (
                "**Q3 Financial Report** (4 పేజీలు) సారాంశం:\n"
                "- **మొత్తం ఆదాయం:** రూ. 48,50,000 (గత ఏడాది కంటే +14%); **ఖర్చులు:** రూ. 31,20,000\n"
                "- **నికర లాభం:** రూ. 17,30,000 (35.7% మార్జిన్), హైదరాబాద్ మరియు బెంగళూరు హోల్‌సేల్ ఆర్డర్ల వల్ల వృద్ధి\n"
                "- **రావలసిన బకాయిలు:** 6 క్లయింట్ల నుండి రూ. 4,10,000 (గడువు: 15 డిసెంబర్ 2026)\n"
                "- **ముఖ్య పనులు:** నవంబర్ 30 లోగా గోడౌన్ లీజు రెన్యువల్ మరియు Q4 GST ఫైలింగ్ పూర్తి చేయడం."
            ),
            "hi": (
                "**Q3 Financial Report** (4 पृष्ठ) का संक्षिप्त सारांश:\n"
                "- **कुल आय:** ₹48,50,000 (+14% वार्षिक वृद्धि); **संचालन व्यय:** ₹31,20,000\n"
                "- **शुद्ध लाभ:** ₹17,30,000 (35.7% मार्जिन), मुख्य वृद्धि हैदराबाद और बेंगलुरु के थोक ऑर्डर से हुई\n"
                "- **बकाया राशि:** 6 ग्राहकों से ₹4,10,000 (अंतिम तिथि: 15 दिसंबर 2026)\n"
                "- **प्रमुख कार्य:** 30 नवंबर तक गोदाम लीज़ का नवीनीकरण और Q4 GST फाइलिंग पूरी करना।"
            ),
            "es": (
                "Resumen de **Q3 Financial Report** (4 páginas):\n"
                "- **Ingresos:** Rs. 48,50,000 (+14% interanual) y **gastos:** Rs. 31,20,000.\n"
                "- **Beneficio neto:** Rs. 17,30,000 (margen del 35,7%), impulsado por pedidos mayoristas en Hyderabad y Bengaluru.\n"
                "- **Cuentas por cobrar:** Rs. 4,10,000 de 6 clientes (vencimiento: 15 de diciembre de 2026).\n"
                "- **Acciones clave:** Renovar el alquiler del almacén antes del 30 de noviembre y presentar el GST del Q4."
            ),
        },
    ),
    (
        "word",
        {
            "kind": "word",
            "format": "docx",
            "words": 165,
            "paragraphs": [
                {"id": 1, "style": "Heading1", "text": "Annual Warehouse Maintenance Notice"},
                {"id": 2, "style": "Normal", "text": "Date: 20 November 2026"},
                {"id": 3, "style": "Normal", "text": "Scheduled electrical and fire-safety inspection will take place on 5 December 2026 from 9:00 AM to 2:00 PM."},
                {"id": 4, "style": "Normal", "text": "All loading bay gates will remain closed during the inspection window. Urgent dispatches must be completed by 4 December 2026."},
                {"id": 5, "style": "Normal", "text": "Contact Operations Manager Ramesh Rao at ext. 204 for exceptions."},
            ],
        },
        {
            "en": (
                "**Summary of Annual Warehouse Maintenance Notice:**\n"
                "- **Event:** Electrical and fire-safety inspection on **5 December 2026, 9:00 AM – 2:00 PM**.\n"
                "- **Impact:** Loading bay gates will be closed; urgent dispatches must finish by **4 December 2026**.\n"
                "- **Contact:** Operations Manager Ramesh Rao (ext. 204)."
            ),
            "te": (
                "**Annual Warehouse Maintenance Notice సారాంశం:**\n"
                "- **కార్యక్రమం:** ఎలక్ట్రికల్ మరియు ఫైర్-సేఫ్టీ తనిఖీ **5 డిసెంబర్ 2026, ఉదయం 9:00 నుండి మధ్యాహ్నం 2:00 వరకు** జరుగుతుంది.\n"
                "- **ప్రభావం:** ఆ సమయంలో లోడింగ్ బే గేట్లు మూసి ఉంటాయి; అత్యవసర డిస్పాచ్‌లు **4 డిసెంబర్ 2026** లోపు పూర్తి చేయాలి.\n"
                "- **సంప్రదించవలసినవారు:** ఆపరేషన్స్ మేనేజర్ రమేష్ రావు (ext. 204)."
            ),
            "hi": (
                "**Annual Warehouse Maintenance Notice का सारांश:**\n"
                "- **कार्यक्रम:** **5 दिसंबर 2026, सुबह 9:00 से दोपहर 2:00 बजे तक** इलेक्ट्रिकल और फायर-सेफ्टी निरीक्षण होगा।\n"
                "- **प्रभाव:** इस दौरान लोडिंग बे के गेट बंद रहेंगे; ज़रूरी डिस्पैच **4 दिसंबर 2026** तक पूरे करें।\n"
                "- **संपर्क:** ऑपरेशंस मैनेजर रमेश राव (ext. 204)।"
            ),
        },
    ),
    (
        "sheet",
        {
            "kind": "sheet",
            "format": "xlsx",
            "sheets": ["November"],
            "active_sheet": "November",
            "used_range": "A1:C6",
            "rows": [
                ["A1: Item", "B1: Qty", "C1: Amount"],
                ["A2: Rice 25kg", "B2: 12", "C2: 14400"],
                ["A3: Sunflower Oil 15L", "B3: 8", "C3: 16800"],
                ["A4: Toor Dal 10kg", "B4: 10", "C4: 13500"],
                ["A5: Sugar 50kg", "B5: 5", "C5: 10500"],
                ["A6: Total", "B6: =SUM(B2:B5) [35]", "C6: =SUM(C2:C5) [55200]"],
            ],
        },
        {
            "en": (
                "**Spreadsheet Summary (`November` sheet, `A1:C6`):**\n"
                "- **4 items** totaling **35 units** and **55,200** in total amount.\n"
                "- Largest expense: **Sunflower Oil 15L** (16,800 for 8 units), followed by **Rice 25kg** (14,400), **Toor Dal 10kg** (13,500), and **Sugar 50kg** (10,500)."
            ),
            "te": (
                "**స్ప్రెడ్‌షీట్ సారాంశం (`November` షీట్, `A1:C6`):**\n"
                "- మొత్తం **4 వస్తువులు**, **35 యూనిట్లు**, మొత్తం విలువ **55,200**.\n"
                "- అత్యధిక ఖర్చు: **Sunflower Oil 15L** (16,800), ఆ తర్వాత **Rice 25kg** (14,400), **Toor Dal 10kg** (13,500), మరియు **Sugar 50kg** (10,500)."
            ),
            "hi": (
                "**स्प्रेडशीट सारांश (`November` शीट, `A1:C6`):**\n"
                "- कुल **4 आइटम**, **35 यूनिट**, कुल राशि **55,200**।\n"
                "- सबसे अधिक खर्च **Sunflower Oil 15L** (16,800) पर है, उसके बाद **Rice 25kg** (14,400), **Toor Dal 10kg** (13,500) और **Sugar 50kg** (10,500)।"
            ),
        },
    ),
    (
        "slides",
        {
            "kind": "slides",
            "format": "pptx",
            "slide_count": 3,
            "slides": [
                {"index": 0, "shapes": [{"id": 1, "text": "2026 Delivery Expansion Plan"}, {"id": 2, "text": "Operations Team · Nov 2026"}], "notes": "Welcome everyone."},
                {"index": 1, "shapes": [{"id": 3, "text": "Key Targets"}, {"id": 4, "text": "Add 3 electric vans\nCut average delivery time from 48h to 24h\nCover 12 new pin codes"}], "notes": "Focus on last-mile speed."},
                {"index": 2, "shapes": [{"id": 5, "text": "Budget & Timeline"}, {"id": 6, "text": "Capital outlay: Rs. 24 Lakhs\nLaunch date: 15 January 2027"}], "notes": "Finance sign-off needed by Dec 10."},
            ],
        },
        {
            "en": (
                "**Presentation Summary (3 slides — 2026 Delivery Expansion Plan):**\n"
                "1. **Title:** Operations Team expansion plan (Nov 2026).\n"
                "2. **Targets:** Add 3 electric vans, halve delivery time (48h → 24h), and expand to 12 new pin codes.\n"
                "3. **Budget & Timeline:** Rs. 24 Lakhs outlay, targeting a **15 January 2027** launch (finance sign-off needed by Dec 10 per speaker notes)."
            ),
            "hi": (
                "**प्रेज़ेंटेशन सारांश (3 स्लाइड — 2026 Delivery Expansion Plan):**\n"
                "1. **शीर्षक:** ऑपरेशंस टीम की विस्तार योजना (नवंबर 2026)।\n"
                "2. **लक्ष्य:** 3 इलेक्ट्रिक वैन जोड़ना, डिलीवरी समय 48 घंटे से घटाकर 24 घंटे करना और 12 नए पिन कोड कवर करना।\n"
                "3. **बजट व समयसीमा:** ₹24 लाख बजट, लॉन्च तिथि **15 जनवरी 2027** (नोट्स के अनुसार 10 दिसंबर तक फाइनेंस मंजूरी आवश्यक)।"
            ),
        },
    ),
]


def generate_multilingual_chat(rng: random.Random) -> list[dict]:
    examples: list[dict] = []
    # Repeat with varied tool availability (both DOC_TOOLS and ALL_TOOLS) so the model
    # learns NOT to call tools unnecessarily during plain conversation.
    for lang, user_msg, assistant_msg in MULTILINGUAL_CHAT_SEEDS:
        for tools in (DOC_TOOLS, ALL_TOOLS):
            examples.append(
                make_example(
                    "multilingual_chat",
                    lang,
                    [
                        {"role": "user", "content": user_msg},
                        {"role": "assistant", "content": assistant_msg},
                    ],
                    tools=tools,
                )
            )
    # Add multi-turn conversational follow-ups
    multi_turns = [
        (
            "en",
            [
                {"role": "user", "content": "Hello!"},
                {"role": "assistant", "content": "Hello! How can I help you with your documents or questions today?"},
                {"role": "user", "content": "What file types can you edit?"},
                {"role": "assistant", "content": "I can edit Word (`.docx`, `.odt`), Excel/spreadsheets (`.xlsx`, `.ods`, `.csv`), PowerPoint (`.pptx`, `.odp`), text/Markdown/JSON files, PDFs (merge, split, rotate, compress, protect, metadata), and ZIP archives using DocHelper's Rust engines."},
            ],
        ),
        (
            "te",
            [
                {"role": "user", "content": "హలో!"},
                {"role": "assistant", "content": "హలో! మీ డాక్యుమెంట్లు లేదా ఏదైనా ప్రశ్నలో నేను ఎలా సహాయం చేయగలను?"},
                {"role": "user", "content": "నువ్వు తెలుగులో డాక్యుమెంట్ సారాంశం చెప్పగలవా?"},
                {"role": "assistant", "content": "అవును! ఏదైనా PDF, Word, Excel లేదా PowerPoint ఫైల్ పేరు చెబితే, నేను దాన్ని చదివి తెలుగులో స్పష్టంగా సారాంశం ఇస్తాను."},
            ],
        ),
        (
            "hi",
            [
                {"role": "user", "content": "हेलो"},
                {"role": "assistant", "content": "नमस्ते! आज मैं आपकी कैसे मदद कर सकता हूँ?"},
                {"role": "user", "content": "क्या आप बिना इंटरनेट के भी काम करते हैं?"},
                {"role": "assistant", "content": "हाँ! मैं पूरी तरह आपके फ़ोन पर ऑफ़लाइन चलता हूँ। दस्तावेज़ पढ़ना, सारांश बनाना और एडिट करना बिना इंटरनेट के होता है। इंटरनेट की ज़रूरत केवल तभी होती है जब आप वेब सर्च का उपयोग करना चाहें।"},
            ],
        ),
    ]
    for lang, turns in multi_turns:
        examples.append(make_example("multilingual_chat", lang, turns, tools=ALL_TOOLS))
        examples.append(make_example("multilingual_chat", lang, turns, tools=DOC_TOOLS))
    rng.shuffle(examples)
    return examples


def generate_summarize_examples(rng: random.Random) -> list[dict]:
    examples: list[dict] = []
    prompts_by_lang = {
        "en": [
            "Summarize {path}",
            "Can you read {path} and give me the key points?",
            "Please give a brief summary of the file {path}.",
            "What is inside {path}?",
        ],
        "te": [
            "{path} డాక్యుమెంట్ సారాంశం చెప్పండి.",
            "{path} ఫైల్ లో ఏముందో తెలుగులో సంక్షిప్తంగా చెప్పు.",
        ],
        "hi": [
            "{path} का सारांश बताइए।",
            "कृपया {path} को पढ़कर मुख्य बातें हिंदी में बताएं।",
        ],
        "es": [
            "Resume el documento {path} por favor.",
        ],
    }

    for kind, read_payload, summaries in DOC_SUMMARIES:
        for path in PATHS[kind]:
            for lang, summary_text in summaries.items():
                templates = prompts_by_lang.get(lang, prompts_by_lang["en"])
                for tpl in templates:
                    examples.append(
                        make_example(
                            f"summarize_{kind}",
                            lang,
                            [
                                {"role": "user", "content": tpl.format(path=path)},
                                tool_call("read_document", {"path": path}),
                                tool_response("read_document", {"ok": True, "path": path, **read_payload}),
                                {"role": "assistant", "content": summary_text},
                            ],
                            tools=ALL_TOOLS if rng.random() < 0.5 else DOC_TOOLS,
                        )
                    )

    # Also train list_files -> read_document two-step discovery when the user only gives a partial name!
    discovery_cases = [
        (
            "en",
            "Summarize my Q3 financial report PDF.",
            {"query": "Q3", "kind": "pdf"},
            PATHS["pdf"][1],
            DOC_SUMMARIES[0][1],
            DOC_SUMMARIES[0][2]["en"],
        ),
        (
            "te",
            "నా Q3 financial report PDF సారాంశం చెప్పు.",
            {"query": "Q3", "kind": "pdf"},
            PATHS["pdf"][1],
            DOC_SUMMARIES[0][1],
            DOC_SUMMARIES[0][2]["te"],
        ),
        (
            "hi",
            "मेरी Monthly Budget स्प्रेडशीट का सारांश बताओ।",
            {"query": "Budget", "kind": "sheet"},
            PATHS["sheet"][0],
            DOC_SUMMARIES[2][1],
            DOC_SUMMARIES[2][2]["hi"],
        ),
        (
            "en",
            "What are the main points in the Quarterly Review presentation?",
            {"query": "Quarterly Review", "kind": "slides"},
            PATHS["slides"][0],
            DOC_SUMMARIES[3][1],
            DOC_SUMMARIES[3][2]["en"],
        ),
    ]
    for lang, prompt, list_args, found_path, payload, answer in discovery_cases:
        for _ in range(4):
            examples.append(
                make_example(
                    "discover_and_summarize",
                    lang,
                    [
                        {"role": "user", "content": prompt},
                        tool_call("list_files", list_args),
                        tool_response(
                            "list_files",
                            {
                                "ok": True,
                                "files": [
                                    {
                                        "path": found_path,
                                        "name": Path(found_path).name,
                                        "kind": list_args["kind"],
                                        "size_bytes": 184320,
                                    }
                                ],
                            },
                        ),
                        tool_call("read_document", {"path": found_path}),
                        tool_response("read_document", {"ok": True, "path": found_path, **payload}),
                        {"role": "assistant", "content": answer},
                    ],
                    tools=ALL_TOOLS,
                )
            )
    return examples


def generate_word_edit_examples(rng: random.Random) -> list[dict]:
    examples: list[dict] = []
    replacements = [
        ("2025", "2026", 4),
        ("Acme Corp", "Vertex Logistics", 3),
        ("Rs. 12,000", "Rs. 14,500", 2),
        ("Draft", "Final", 5),
        ("Hyderabad", "Visakhapatnam", 3),
    ]
    for path in PATHS["word"]:
        for old, new, count in replacements:
            prompts = [
                ("en", f"In {path}, replace all occurrences of '{old}' with '{new}'."),
                ("hi", f"{path} में हर जगह '{old}' को '{new}' से बदल दें।"),
                ("te", f"{path} లో '{old}' ఉన్న చోటల్లా '{new}' గా మార్చండి."),
            ]
            lang, user_msg = rng.choice(prompts)
            reply = {
                "en": f"Replaced {count} occurrence(s) of `{old}` with `{new}` and saved `{path}`.",
                "hi": f"`{path}` में `{old}` को `{new}` से {count} बार बदलकर फ़ाइल सेव कर दी गई है।",
                "te": f"`{path}` లో `{old}` ను `{new}` గా {count} చోట్ల మార్చి ఫైల్‌ను సేవ్ చేశాను.",
            }[lang]
            examples.append(
                make_example(
                    "word_replace",
                    lang,
                    [
                        {"role": "user", "content": user_msg},
                        tool_call(
                            "word_edit",
                            {"action": "replace_all", "path": path, "find": old, "replace": new},
                        ),
                        tool_response(
                            "word_edit",
                            {"ok": True, "action": "replace_all", "replacements": count, "saved_path": path},
                        ),
                        {"role": "assistant", "content": reply},
                    ],
                )
            )

    # Read-then-edit specific paragraph
    for path in PATHS["word"][:3]:
        examples.append(
            make_example(
                "word_set_paragraph",
                "en",
                [
                    {"role": "user", "content": f"Update the contact line in {path} to say 'Contact Priya Sharma at ext. 310'."},
                    tool_call("read_document", {"path": path}),
                    tool_response(
                        "read_document",
                        {
                            "ok": True,
                            "path": path,
                            "kind": "word",
                            "paragraphs": [
                                {"id": 1, "style": "Heading1", "text": "Office Notice"},
                                {"id": 2, "style": "Normal", "text": "Contact Ramesh Rao at ext. 204."},
                            ],
                        },
                    ),
                    tool_call(
                        "word_edit",
                        {
                            "action": "set_paragraph",
                            "path": path,
                            "para_id": 2,
                            "text": "Contact Priya Sharma at ext. 310.",
                        },
                    ),
                    tool_response("word_edit", {"ok": True, "action": "set_paragraph", "saved_path": path}),
                    {"role": "assistant", "content": f"Updated paragraph 2 to \"Contact Priya Sharma at ext. 310.\" and saved `{path}`."},
                ],
            )
        )

    # Append paragraph, insert table, create new docx, export PDF
    create_specs = [
        (
            "en",
            "Create a new Word document named Leave_Request with a heading 'Leave Application' and a polite 2-day sick leave request.",
            "Leave_Request",
            [
                "Leave Application",
                "Dear Manager,",
                "I am unwell today and kindly request two days of sick leave. I will ensure all urgent tasks are handed over and resume work once recovered.",
                "Thank you for your understanding.",
            ],
        ),
        (
            "hi",
            "Notice_Holiday नाम से एक नया Word डॉक्यूमेंट बनाएं जिसमें कल ऑफिस बंद रहने की सूचना हो।",
            "Notice_Holiday",
            [
                "अवकाश सूचना",
                "सभी कर्मचारियों को सूचित किया जाता है कि कल कार्यालय बंद रहेगा।",
                "नियमित कार्य अगले कार्यदिवस से पूर्ववत प्रारंभ होगा।",
            ],
        ),
        (
            "te",
            "Meeting_Notes అనే కొత్త Word ఫైల్ తయారు చేసి అందులో రేపు ఉదయం 10 గంటలకు మీటింగ్ ఉందని రాయండి.",
            "Meeting_Notes",
            [
                "మీటింగ్ నోట్స్",
                "రేపు ఉదయం 10:00 గంటలకు ఆఫీసులో ముఖ్యమైన సమీక్ష సమావేశం ఉంది.",
                "దయచేసి అందరూ సమయానికి హాజరు కాగలరు.",
            ],
        ),
    ]
    for lang, prompt, out_name, paras in create_specs:
        saved = f"/storage/emulated/0/Documents/DocHelper/{out_name}.docx"
        examples.append(
            make_example(
                "word_create",
                lang,
                [
                    {"role": "user", "content": prompt},
                    tool_call("word_edit", {"action": "create", "output_name": out_name, "paragraphs": paras}),
                    tool_response("word_edit", {"ok": True, "action": "create", "saved_path": saved}),
                    {
                        "role": "assistant",
                        "content": f"Created `{saved}` with {len(paras)} paragraphs." if lang == "en"
                        else (f"`{saved}` नई Word फ़ाइल बना दी गई है।" if lang == "hi" else f"`{saved}` కొత్త Word డాక్యుమెంట్ తయారు చేసి సేవ్ చేశాను."),
                    },
                ],
            )
        )

    for path in PATHS["word"][:3]:
        out_pdf = path.rsplit(".", 1)[0] + ".pdf"
        examples.append(
            make_example(
                "word_export_pdf",
                "en",
                [
                    {"role": "user", "content": f"Convert {path} to PDF."},
                    tool_call("word_edit", {"action": "export_pdf", "path": path}),
                    tool_response("word_edit", {"ok": True, "action": "export_pdf", "saved_path": out_pdf, "pages": 2}),
                    {"role": "assistant", "content": f"Exported `{path}` to PDF ({out_pdf}, 2 pages)."},
                ],
            )
        )
    return examples


def generate_sheet_edit_examples(rng: random.Random) -> list[dict]:
    examples: list[dict] = []
    cell_edits = [
        (
            "en",
            "In {path}, set B2 to 1500, B3 to 2450, and B4 to =SUM(B2:B3).",
            [{"ref": "B2", "value": "1500"}, {"ref": "B3", "value": "2450"}, {"ref": "B4", "value": "=SUM(B2:B3)"}],
            {"B4": "3950"},
        ),
        (
            "te",
            "{path} లో C5 సెల్‌లో `=SUM(C2:C4)` ఫార్ములా వేసి సేవ్ చేయి.",
            [{"ref": "C5", "value": "=SUM(C2:C4)"}],
            {"C5": "44700"},
        ),
        (
            "hi",
            "{path} में D2 को 18% और D3 को `=C3*D2` सेट करो।",
            [{"ref": "D2", "value": "18%"}, {"ref": "D3", "value": "=C3*D2"}],
            {"D2": "18%", "D3": "3024"},
        ),
    ]
    for path in PATHS["sheet"]:
        for lang, tpl, cells, computed in cell_edits:
            examples.append(
                make_example(
                    "sheet_set_cells",
                    lang,
                    [
                        {"role": "user", "content": tpl.format(path=path)},
                        tool_call("sheet_edit", {"action": "set_cells", "path": path, "sheet_index": 0, "cells": cells}),
                        tool_response(
                            "sheet_edit",
                            {"ok": True, "action": "set_cells", "updated": len(cells), "computed": computed, "saved_path": path},
                        ),
                        {
                            "role": "assistant",
                            "content": (
                                f"Updated {len(cells)} cell(s) in `{path}` and recalculated formulas ({computed})."
                                if lang == "en"
                                else (
                                    f"`{path}` లో {len(cells)} సెల్(ల)ను అప్‌డేట్ చేసి ఫార్ములాలను లెక్కించి సేవ్ చేశాను ({computed})."
                                    if lang == "te"
                                    else f"`{path}` में {len(cells)} सेल अपडेट करके फ़ॉर्मूला री-कैलकुलेट और सेव कर दिया गया है ({computed})।"
                                )
                            ),
                        },
                    ],
                )
            )

    # Create a new spreadsheet with formulas, add sheet, insert rows, export PDF
    examples.append(
        make_example(
            "sheet_create",
            "en",
            [
                {"role": "user", "content": "Create a new spreadsheet called Trip_Expenses with columns Item and Cost for Fuel (1800), Toll (450), Food (950), and a Total formula."},
                tool_call(
                    "sheet_edit",
                    {
                        "action": "create",
                        "output_name": "Trip_Expenses",
                        "name": "Expenses",
                        "cells": [
                            {"ref": "A1", "value": "Item"},
                            {"ref": "B1", "value": "Cost"},
                            {"ref": "A2", "value": "Fuel"},
                            {"ref": "B2", "value": "1800"},
                            {"ref": "A3", "value": "Toll"},
                            {"ref": "B3", "value": "450"},
                            {"ref": "A4", "value": "Food"},
                            {"ref": "B4", "value": "950"},
                            {"ref": "A5", "value": "Total"},
                            {"ref": "B5", "value": "=SUM(B2:B4)"},
                        ],
                    },
                ),
                tool_response(
                    "sheet_edit",
                    {
                        "ok": True,
                        "action": "create",
                        "saved_path": "/storage/emulated/0/Documents/DocHelper/Trip_Expenses.xlsx",
                        "computed": {"B5": "3200"},
                    },
                ),
                {"role": "assistant", "content": "Created `/storage/emulated/0/Documents/DocHelper/Trip_Expenses.xlsx` with Fuel (1800), Toll (450), Food (950), and `=SUM(B2:B4)` totaling **3200**."},
            ],
        )
    )
    for path in PATHS["sheet"][:2]:
        examples.append(
            make_example(
                "sheet_structure",
                "en",
                [
                    {"role": "user", "content": f"Insert 2 blank rows at row 3 in {path}."},
                    tool_call("sheet_edit", {"action": "insert_rows", "path": path, "sheet_index": 0, "at": 2, "count": 2}),
                    tool_response("sheet_edit", {"ok": True, "action": "insert_rows", "saved_path": path}),
                    {"role": "assistant", "content": f"Inserted 2 rows starting at row 3 in `{path}` and adjusted all formulas."},
                ],
            )
        )
        examples.append(
            make_example(
                "sheet_export_pdf",
                "en",
                [
                    {"role": "user", "content": f"Export {path} to PDF."},
                    tool_call("sheet_edit", {"action": "export_pdf", "path": path}),
                    tool_response("sheet_edit", {"ok": True, "action": "export_pdf", "saved_path": path.rsplit(".", 1)[0] + ".pdf", "pages": 1}),
                    {"role": "assistant", "content": f"Exported `{path}` to PDF (1 page)."},
                ],
            )
        )
    return examples


def generate_slide_edit_examples(rng: random.Random) -> list[dict]:
    examples: list[dict] = []
    for path in PATHS["slides"]:
        examples.append(
            make_example(
                "slide_add",
                "en",
                [
                    {"role": "user", "content": f"Add a new slide titled 'Next Steps' with bullet points 'Finalize budget' and 'Start pilot' at the end of {path}."},
                    tool_call(
                        "slide_edit",
                        {
                            "action": "add_slide",
                            "path": path,
                            "title": "Next Steps",
                            "text": "Finalize budget\nStart pilot",
                        },
                    ),
                    tool_response("slide_edit", {"ok": True, "action": "add_slide", "slide_index": 3, "saved_path": path}),
                    {"role": "assistant", "content": f"Added slide 4 ('Next Steps') to `{path}` and saved the deck."},
                ],
            )
        )
        examples.append(
            make_example(
                "slide_move_delete",
                "en",
                [
                    {"role": "user", "content": f"Move slide 3 to slide 1 in {path}."},
                    tool_call("slide_edit", {"action": "move_slide", "path": path, "slide_index": 2, "to_index": 0}),
                    tool_response("slide_edit", {"ok": True, "action": "move_slide", "saved_path": path}),
                    {"role": "assistant", "content": f"Moved slide 3 to position 1 in `{path}`."},
                ],
            )
        )
        examples.append(
            make_example(
                "slide_notes",
                "en",
                [
                    {"role": "user", "content": f"Set speaker notes on slide 1 of {path} to 'Introduce team and review Q3 goals.'"},
                    tool_call("slide_edit", {"action": "set_notes", "path": path, "slide_index": 0, "text": "Introduce team and review Q3 goals."}),
                    tool_response("slide_edit", {"ok": True, "action": "set_notes", "saved_path": path}),
                    {"role": "assistant", "content": f"Updated speaker notes for slide 1 in `{path}`."},
                ],
            )
        )
        examples.append(
            make_example(
                "slide_read_edit_shape",
                "en",
                [
                    {"role": "user", "content": f"Fix the typo 'Q3 Reveiw' on slide 1 of {path} to 'Q3 Review'."},
                    tool_call("read_document", {"path": path, "page_range": "1"}),
                    tool_response(
                        "read_document",
                        {
                            "ok": True,
                            "kind": "slides",
                            "slides": [{"index": 0, "shapes": [{"id": 10, "text": "Q3 Reveiw"}]}],
                        },
                    ),
                    tool_call("slide_edit", {"action": "set_shape_text", "path": path, "slide_index": 0, "shape_id": 10, "paragraphs": ["Q3 Review"]}),
                    tool_response("slide_edit", {"ok": True, "action": "set_shape_text", "saved_path": path}),
                    {"role": "assistant", "content": f"Fixed the title on slide 1 to 'Q3 Review' and saved `{path}`."},
                ],
            )
        )

    examples.append(
        make_example(
            "slide_create",
            "en",
            [
                {"role": "user", "content": "Create a 2-slide PowerPoint presentation named Solar_Overview about solar panel benefits."},
                tool_call(
                    "slide_edit",
                    {
                        "action": "create",
                        "output_name": "Solar_Overview",
                        "slides": [
                            {"title": "Solar Panel Benefits", "body": "Clean, renewable energy for homes and offices"},
                            {"title": "Key Advantages", "body": "Lower electricity bills\nLow maintenance\n25-year lifespan"},
                        ],
                    },
                ),
                tool_response("slide_edit", {"ok": True, "action": "create", "saved_path": "/storage/emulated/0/Documents/DocHelper/Solar_Overview.pptx", "slide_count": 2}),
                {"role": "assistant", "content": "Created `/storage/emulated/0/Documents/DocHelper/Solar_Overview.pptx` with 2 slides."},
            ],
        )
    )
    return examples


def generate_text_pdf_archive_examples(rng: random.Random) -> list[dict]:
    examples: list[dict] = []

    # Text / JSON editing
    for path in PATHS["text"]:
        if path.endswith(".json"):
            examples.append(
                make_example(
                    "text_format_json",
                    "en",
                    [
                        {"role": "user", "content": f"Pretty-print the JSON in {path} with 2-space indentation."},
                        tool_call("text_edit", {"action": "format_json", "path": path, "indent": 2}),
                        tool_response("text_edit", {"ok": True, "action": "format_json", "saved_path": path}),
                        {"role": "assistant", "content": f"Formatted `{path}` with 2-space indentation and saved it."},
                    ],
                )
            )
        else:
            examples.append(
                make_example(
                    "text_append",
                    "en",
                    [
                        {"role": "user", "content": f"Append '- Call electricity board before 5 PM' to {path}."},
                        tool_call("text_edit", {"action": "append", "path": path, "text": "\n- Call electricity board before 5 PM"}),
                        tool_response("text_edit", {"ok": True, "action": "append", "saved_path": path}),
                        {"role": "assistant", "content": f"Appended the reminder to `{path}` while keeping its original encoding and line endings."},
                    ],
                )
            )

    # PDF operations (merge, extract, rotate, compress, protect, metadata)
    pdf_a, pdf_b, pdf_c = PATHS["pdf"][0], PATHS["pdf"][1], PATHS["pdf"][2]
    pdf_cases = [
        (
            "en",
            f"Merge {pdf_a} and {pdf_b} into Combined_Docs.",
            {"action": "merge", "paths": [pdf_a, pdf_b], "output_name": "Combined_Docs"},
            {"ok": True, "action": "merge", "saved_path": "/storage/emulated/0/Documents/DocHelper/Combined_Docs.pdf"},
            "Merged both PDFs into `/storage/emulated/0/Documents/DocHelper/Combined_Docs.pdf`.",
        ),
        (
            "en",
            f"Extract pages 1-2 from {pdf_b} as Q3_Highlights.",
            {"action": "extract_pages", "path": pdf_b, "pages": "1-2", "output_name": "Q3_Highlights"},
            {"ok": True, "action": "extract_pages", "saved_path": "/storage/emulated/0/Documents/DocHelper/Q3_Highlights.pdf"},
            "Extracted pages 1–2 into `/storage/emulated/0/Documents/DocHelper/Q3_Highlights.pdf`.",
        ),
        (
            "en",
            f"Rotate page 2 of {pdf_c} by 90 degrees clockwise.",
            {"action": "rotate_pages", "path": pdf_c, "pages": "2", "degrees": 90},
            {"ok": True, "action": "rotate_pages", "saved_path": "/storage/emulated/0/Documents/DocHelper/rotated.pdf"},
            "Rotated page 2 clockwise by 90° and saved `/storage/emulated/0/Documents/DocHelper/rotated.pdf`.",
        ),
        (
            "hi",
            f"{pdf_b} को strong लेवल पर कंप्रेस करके छोटा कर दो।",
            {"action": "compress", "path": pdf_b, "level": "strong"},
            {"ok": True, "action": "compress", "original_bytes": 4200000, "compressed_bytes": 1350000, "saved_path": "/storage/emulated/0/Documents/DocHelper/compressed.pdf"},
            "PDF को कंप्रेस कर दिया गया है (4.0 MB से 1.3 MB) और `/storage/emulated/0/Documents/DocHelper/compressed.pdf` पर सेव किया गया है।",
        ),
        (
            "te",
            f"{pdf_a} కు 'office2026' పాస్‌వర్డ్ పెట్టి లాక్ చేయండి.",
            {"action": "protect", "path": pdf_a, "user_password": "office2026"},
            {"ok": True, "action": "protect", "saved_path": "/storage/emulated/0/Documents/DocHelper/protected.pdf"},
            "AES-256 పాస్‌వర్డ్‌తో PDF ను లాక్ చేసి `/storage/emulated/0/Documents/DocHelper/protected.pdf` లో సేవ్ చేశాను.",
        ),
    ]
    for lang, prompt, args, resp, answer in pdf_cases:
        for _ in range(3):
            examples.append(
                make_example(
                    "pdf_edit",
                    lang,
                    [
                        {"role": "user", "content": prompt},
                        tool_call("pdf_edit", args),
                        tool_response("pdf_edit", resp),
                        {"role": "assistant", "content": answer},
                    ],
                )
            )

    # Archive operations
    for arc in PATHS["archive"]:
        examples.append(
            make_example(
                "archive_extract",
                "en",
                [
                    {"role": "user", "content": f"Extract all files from {arc}."},
                    tool_call("archive_edit", {"action": "extract_all", "path": arc}),
                    tool_response("archive_edit", {"ok": True, "action": "extract_all", "written_count": 7, "output_dir": "/storage/emulated/0/Documents/DocHelper/Extracted"}),
                    {"role": "assistant", "content": f"Extracted 7 files from `{arc}` into `/storage/emulated/0/Documents/DocHelper/Extracted`."},
                ],
            )
        )
    examples.append(
        make_example(
            "archive_zip",
            "en",
            [
                {"role": "user", "content": f"Zip {pdf_a} and {PATHS['word'][0]} into Monthly_Bundle."},
                tool_call("archive_edit", {"action": "create_zip", "paths": [pdf_a, PATHS["word"][0]], "output_name": "Monthly_Bundle"}),
                tool_response("archive_edit", {"ok": True, "action": "create_zip", "packed_count": 2, "saved_path": "/storage/emulated/0/Documents/DocHelper/Monthly_Bundle.zip"}),
                {"role": "assistant", "content": "Packed 2 files into `/storage/emulated/0/Documents/DocHelper/Monthly_Bundle.zip`."},
            ],
        )
    )
    return examples


def generate_web_search_and_combined_examples(rng: random.Random) -> list[dict]:
    examples: list[dict] = []
    web_cases = [
        (
            "en",
            "Search the web for the standard GST slabs in India.",
            "India GST tax slabs",
            [
                {"title": "Goods and Services Tax (India) - Wikipedia", "url": "https://en.wikipedia.org/wiki/Goods_and_Services_Tax_(India)", "snippet": "GST in India is levied across slabs including 0%, 5%, 12%, 18%, and 28% depending on the category of goods and services."},
            ],
            "According to the search results, India's standard GST slabs are **0%, 5%, 12%, 18%, and 28%**, depending on the category of goods and services.",
        ),
        (
            "te",
            "ఇంటర్నెట్‌లో హైదరాబాద్ నుండి విశాఖపట్నం దూరం ఎంత ఉందో వెతకండి.",
            "Hyderabad to Visakhapatnam road distance km",
            [
                {"title": "Hyderabad to Visakhapatnam Distance", "url": "https://example.org/hyd-vizag", "snippet": "The road distance from Hyderabad to Visakhapatnam via NH65 and NH16 is approximately 620 km (about 11 to 12 hours by car)."},
            ],
            "సెర్చ్ ఫలితాల ప్రకారం హైదరాబాద్ నుండి విశాఖపట్నం రహదారి దూరం సుమారు **620 కి.మీ** (కారులో దాదాపు 11 నుండి 12 గంటలు పడుతుంది).",
        ),
        (
            "hi",
            "इंटरनेट पर खोजें कि भारत में UPI लेनदेन की सामान्य दैनिक सीमा क्या है।",
            "India UPI daily transaction limit NPCI",
            [
                {"title": "NPCI UPI Transaction Limits", "url": "https://example.org/npci-upi", "snippet": "Standard person-to-person UPI transaction limit is Rs. 1,00,000 per day, with higher limits (up to Rs. 5,00,000) for specific categories like tax payments, hospitals, and education."},
            ],
            "खोज परिणामों के अनुसार, सामान्य UPI लेनदेन की दैनिक सीमा **₹1,00,000** है, जबकि टैक्स भुगतान, अस्पताल और शिक्षा जैसी कुछ श्रेणियों के लिए यह सीमा **₹5,00,000** तक होती है।",
        ),
    ]
    for lang, prompt, query, results, answer in web_cases:
        for _ in range(4):
            examples.append(
                make_example(
                    "web_search",
                    lang,
                    [
                        {"role": "user", "content": prompt},
                        tool_call("web_search", {"query": query, "max_results": 5}),
                        tool_response("web_search", {"ok": True, "query": query, "results": results}),
                        {"role": "assistant", "content": answer},
                    ],
                    tools=ALL_TOOLS,
                )
            )

    # Combined multi-tool workflow: web search -> create a Word summary or update a spreadsheet!
    examples.append(
        make_example(
            "web_plus_word",
            "en",
            [
                {"role": "user", "content": "Search the web for ISO 8601 date format rules and create a Word note named ISO_Dates summarizing them."},
                tool_call("web_search", {"query": "ISO 8601 date format specification", "max_results": 3}),
                tool_response(
                    "web_search",
                    {
                        "ok": True,
                        "results": [
                            {"title": "ISO 8601 - Wikipedia", "url": "https://en.wikipedia.org/wiki/ISO_8601", "snippet": "ISO 8601 represents calendar dates as YYYY-MM-DD, times as HH:MM:SS, and UTC offsets as Z or ±HH:MM."}
                        ],
                    },
                ),
                tool_call(
                    "word_edit",
                    {
                        "action": "create",
                        "output_name": "ISO_Dates",
                        "paragraphs": [
                            "ISO 8601 Date Format Summary",
                            "Calendar dates use YYYY-MM-DD (for example, 2026-11-28).",
                            "Times use 24-hour HH:MM:SS with UTC suffix Z or offset ±HH:MM.",
                        ],
                    },
                ),
                tool_response("word_edit", {"ok": True, "action": "create", "saved_path": "/storage/emulated/0/Documents/DocHelper/ISO_Dates.docx"}),
                {"role": "assistant", "content": "I looked up ISO 8601 and saved a summary Word document at `/storage/emulated/0/Documents/DocHelper/ISO_Dates.docx`."},
            ],
            tools=ALL_TOOLS,
        )
    )

    # Error handling / missing file graceful response
    examples.append(
        make_example(
            "tool_error_handling",
            "en",
            [
                {"role": "user", "content": "Summarize /storage/emulated/0/Download/missing.pdf"},
                tool_call("read_document", {"path": "/storage/emulated/0/Download/missing.pdf"}),
                tool_response("read_document", {"ok": False, "error": "File not found: /storage/emulated/0/Download/missing.pdf"}),
                tool_call("list_files", {"query": "missing", "kind": "pdf"}),
                tool_response("list_files", {"ok": True, "files": []}),
                {"role": "assistant", "content": "I couldn't find `/storage/emulated/0/Download/missing.pdf` or any matching PDF in your library. Please check the file name or pick the file directly."},
            ],
            tools=ALL_TOOLS,
        )
    )
    return examples


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, default=default_work_dir())
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--val-ratio", type=float, default=0.1)
    parser.add_argument(
        "--repeat",
        type=int,
        default=3,
        help="Replicate/shuffle passes for balanced epoch sizing (default 3).",
    )
    args = parser.parse_args()

    rng = random.Random(args.seed)
    data_dir = args.work_dir.resolve() / "data"
    data_dir.mkdir(parents=True, exist_ok=True)

    base_examples = (
        generate_multilingual_chat(rng)
        + generate_summarize_examples(rng)
        + generate_word_edit_examples(rng)
        + generate_sheet_edit_examples(rng)
        + generate_slide_edit_examples(rng)
        + generate_text_pdf_archive_examples(rng)
        + generate_web_search_and_combined_examples(rng)
    )
    rng.shuffle(base_examples)

    val_count = max(16, int(len(base_examples) * args.val_ratio))
    val_examples = base_examples[:val_count]
    train_core = base_examples[val_count:]

    train_examples: list[dict] = []
    for _ in range(max(1, args.repeat)):
        chunk = list(train_core)
        rng.shuffle(chunk)
        train_examples.extend(chunk)

    train_path = data_dir / "dochelper_train.jsonl"
    val_path = data_dir / "dochelper_val.jsonl"

    with train_path.open("w", encoding="utf-8") as f:
        for ex in train_examples:
            f.write(json.dumps(ex, ensure_ascii=False) + "\n")

    with val_path.open("w", encoding="utf-8") as f:
        for ex in val_examples:
            f.write(json.dumps(ex, ensure_ascii=False) + "\n")

    cats: dict[str, int] = {}
    langs: dict[str, int] = {}
    for ex in base_examples:
        cats[ex["category"]] = cats.get(ex["category"], 0) + 1
        langs[ex["language"]] = langs.get(ex["language"], 0) + 1

    print(f"Unique examples: {len(base_examples)}")
    print(f"Train written:   {len(train_examples)} -> {train_path}")
    print(f"Val written:     {len(val_examples)} -> {val_path}")
    print("Categories:", json.dumps(cats, sort_keys=True))
    print("Languages: ", json.dumps(langs, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
