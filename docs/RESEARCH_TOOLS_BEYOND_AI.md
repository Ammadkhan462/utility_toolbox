# Tools a chatbot can't replace (research, Dec 2026)

Chatbots (ChatGPT, Claude, Gemini) now handle text tasks well: writing, summarising, translating pasted text, maths, reading an uploaded photo or PDF. They can't use the phone's hardware or sensors, work offline, act at OS level (widgets, tiles, alarms, share/text-selection menus, default-app handlers), or produce files that meet an exact spec. Toolbox should grow in those areas.

Install counts are estimates from AppGoblin (a third-party tracker); Play and AppBrain pages didn't load. There is no country-level split, and anything marked unverified couldn't be confirmed.

## Ranked candidates

| # | Tool | Why a chatbot can't | Demand signal | Use | Effort | Policy risk |
|---|---|---|---|---|---|---|
| 1 | Prayer times + Qibla + Adhan alerts + Tasbih counter | Compass, scheduled alarms, offline | Muslim Pro ~129M; ID prayer app 6.5M; Tasbeeh counter 10.9M | Daily ×5 | M | Low–Med: pick city or coarse location; exact alarms restricted on Android 14+ (use setAlarmClock) |
| 2 | Step counter (pedometer) | Hardware step sensor, runs all day | Step Counter 119.6M | Daily | M | Low: ACTIVITY_RECOGNITION; tick fitness in Health declaration |
| 3 | Compress video to a target size (16 MB WhatsApp, 25 MB email) | Re-encodes a video file | Panda Video Compress 16.4M | Weekly | M | None. FFmpegKit upstream retired 2025; Media3 Transformer keeps it small |
| 4 | GPS land area and distance (marla/kanal, bigha, hektar) | GPS in the field, offline | GPS Fields Area Measure ~26.9M | Occasional, high value | M | Low with while-in-use location; bigha varies by state |
| 5 | Text-selection actions (Convert, QR, Calculate) beside the existing Translate | OS-level menu in every app | Android PROCESS_TEXT (retention, no install data) | Daily | S | None |
| 6 | Balance / USSD quick-dial per operator (Jazz, Zong, Telenor, Jio, Airtel, GP, Telkomsel) | Can tell you the code but can't dial | ProPakistani and UrduPoint code guides; volume unverified | Daily | S | Low: ACTION_DIAL only, no CALL_PHONE; codes need updates |
| 7 | Magnifier (zoom, torch, freeze) | Live camera | Cozy Magnifier 19.6M | Daily for older users | S | None |
| 8 | Phone check-up and battery health (screen, touch, speaker, mic, sensors; PDF report) | Drives the device's hardware | AccuBattery 41.4M | Occasional / daily | M | Low |
| 9 | Who's on my Wi-Fi + signal meter | Local network and Wi-Fi radio | Fing 79.6M | Weekly | M | Low–Med: NEARBY_WIFI_DEVICES; MAC addresses mostly hidden on Android 10+ |
| 10 | Sound meter (dB) | Live microphone | Sound Meter 20.6M | Occasional | S | Low |
| 11 | Exam and government form presets (SSC/UPSC/IBPS, NADRA/FPSC/PPSC, BD jobs, CPNS) on top of Compress to Exact Size | Exact KB and pixel files | Many dedicated web resizers; SSC photo 20–50 KB | Seasonal | S | None; specs change, make them updatable |
| 12 | Screen recorder | OS screen capture | XRecorder 423.6M (crowded) | Weekly | M–L | Med: mediaProjection foreground-service declaration |
| 13 | Private document wallet with expiry reminders | Private files stay on device | Unverified | Occasional | M | Low; Data safety must say stored on device |
| 14 | IR remote (TV, AC) | IR blaster hardware | Mi Remote 182.9M (mostly preinstalled) | Daily for owners | L | Low; IR code database licence unverified |

Best first wave (small, low risk): 5, 6, 7, 10, 11. Then 1 and 2 for daily opens and widget/tile value. Also cheap: live Camera Translate, an EXIF/location remover before sharing, and a business-card scan into Contacts via the insert intent.

## Avoid

1. Call recorder / caller ID / number tracker: SMS and Call Log restrictions; Accessibility call recording banned in 2022.
2. WhatsApp status saver / auto-reply: all-files access, notification listener or Accessibility, and trademark risk.
3. Cleaner / RAM booster / duplicate-photo finder: deceptive-behaviour enforcement and media permission limits.
4. VPN / ad blocker / "free internet": heavy policy scrutiny; the Indonesia Tools chart is already full of VPNs.
5. AI chat / writer / summariser / homework solver and App lock: chatbots do the first well and free; App lock needs Accessibility or usage access.

## Sources

TechRadar chatbot-vs-apps test; How-To Geek via Yahoo; TechCrunch on India's 2025 downloads; Geo.tv on Pakistan's 2025 searches; Play Indonesia Tools chart; AppGoblin app pages (Muslim Pro, Waktu Sholat, Tasbeeh, Step Counter, Panda Video Compress, GPS Fields Area Measure, Cozy Magnifier, AccuBattery, Fing, Sound Meter, XRecorder, Mi Remote); ProPakistani and UrduPoint USSD guides; onlineresult.in and sahisarkarijobs exam resizers; Android Developers on PROCESS_TEXT, exact alarms and foreground-service types; Google Play policy pages on sensitive permissions, photo/video permissions and the health declaration.
