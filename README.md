<div align="center">
  <img src="docs/icon.png" alt="SlimVid icon" width="160" height="160" />
  <h1>SlimVid</h1>
  <p><strong>243 МБ → 14 МБ (−94%) за секунды. Перетащил видео, нажал ⌘V в Telegram.</strong></p>
  <p>Нативное macOS-приложение (Swift + SwiftUI) и расширение для Google Chrome поверх вашего локального <code>ffmpeg-full</code> на Apple Silicon.</p>

  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+ Apple Silicon" />
    <img src="https://img.shields.io/badge/Swift-6%20%2B%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6 + SwiftUI" />
    <img src="https://img.shields.io/badge/Chrome-Manifest%20V3%20Side%20Panel-2563EB?style=flat-square&logo=googlechrome&logoColor=white" alt="Chrome Manifest V3" />
    <img src="https://img.shields.io/badge/FFmpeg-libx264%20CRF%2024-059669?style=flat-square&logo=ffmpeg&logoColor=white" alt="FFmpeg libx264 CRF 24" />
    <img src="https://img.shields.io/badge/100%25-Local%20%26%20Offline-0F766E?style=flat-square" alt="100% Local" />
  </p>
</div>

---

Запись экрана macOS (`⌘⇧5`) весит 200–400 МБ за пару минут. Telegram режет её по лимиту, Notion грузит вечность, Slack отказывается принимать файл, а онлайн-компрессоры просят подписку, тормозят на загрузке и уносят ваши скринкасты на чужие серверы.

**SlimVid решает это в два действия.** Кидаете файл в окно, на иконку в Dock или в боковую панель Chrome. Через несколько секунд рядом лежит готовый MP4 в 10–17 раз легче, с исходной чёткостью Retina 60 fps и точными цветами QuickTime. Нажимаете **«Копировать»**, жмёте **⌘V** прямо в чат или документ.

> **100% локально.** Видео никогда не покидает ваш Mac. Нет облаков, подписок, лимитов по весу и аналитики. Работает даже с выключенным Wi-Fi.

---

## Что происходит с реальным видео

Замеры на Apple Silicon (локальный `ffmpeg-full`, пресет **Баланс**, `libx264 CRF 24`):

| Сценарий | Исходник | После SlimVid | Экономия | Итоговые параметры |
|---|---|---|---|---|
| Запись экрана Retina (`3420×1814`, 60 fps, без звука) | `50,5 МБ` | `4,6 МБ` | **−91%** | `3420×1814`, `60 fps`, `yuv420p`, `bt709/tv`, `+faststart` |
| Скринкаст с нечётными краями (`2561×1441`, 60 fps) | `37,9 МБ` | `1,7 МБ` | **−95%** | `2560×1440` (безопасное чётное приведение), `60 fps`, `bt709/tv` |
| Клип 1440p со звуком (`Суперлёгкое` для Telegram/Web) | `2560×1440 @ 60 fps` | `1920×1080 @ 30 fps` | до **−96%** | `AAC 192k`, без апскейла мелких роликов |

---

## Почему SlimVid, а не онлайн-сервисы и HandBrake

| | Онлайн-компрессоры | Расширения на `ffmpeg.wasm` | HandBrake | **SlimVid (App + Chrome)** |
|---|---|---|---|---|
| **Скорость на Apple Silicon** | Зависит от аплоада | В 10–25× медленнее (WASM) | Быстро | **Нативная скорость всех ядер + NEON** |
| **Лимит размера файла** | 50–200 МБ / paywall | Падает по RAM > 1 ГБ | Нет | **Нет (потоковая обработка с диска)** |
| **Приватность** | Файл уходит в облако | Локально | Локально | **100% локально на вашем Mac** |
| **Скорость работы (кликов)** | 6–8 кликов + ожидание | 5 кликов + выбор папки | 10+ настроек каждый раз | **1 перетаскивание → готово** |
| **Кнопка «Копировать» для ⌘V** | Нет | Невозможно в Web API | Нет | **Да (реальный `.mp4` в `NSPasteboard`)** |
| **Цвета в QuickTime и браузерах** | Часто «выцветают» | По-разному | Нужна ручная настройка | **Точные теги `bt709 / tv` по умолчанию** |

---

## Две точки входа, один движок

Одна установка даёт сразу оба инструмента, работающих на общем Swift-ядре `SlimVidCore`:

### 1. Нативное приложение `/Applications/SlimVid.app`
* **Drag & Drop** в окно, через выбор файлов (`⌘O`) или прямо на иконку **SlimVid** в Dock (поддержка `.mov`, `.mp4`, `.m4v`, `.mkv`, `.webm` и целых папок).
* **Параллельная очередь** до 2 видео одновременно с превью кадров, реальным прогрессом из `-progress pipe:1`, ETA и скоростью (`3.4×`).
* **Наглядный итог** по каждому файлу (`243 МБ → 14 МБ (−94%)`), кнопка **«Копировать»** (вставляет сам файл по `⌘V` в Telegram, Notion, Gmail, Slack), кнопка **«В Finder»** и системное уведомление macOS по завершении очереди.
* **Безопасность файлов:** оригинал никогда не перезаписывается (`_compressed.mp4`, `_compressed_2.mp4`, ...), временный файл скрыт до успешного `exit 0` и удаляется при отмене.
* **Корректная работа с именами macOS:** кириллица, пробелы и неразрывные пробелы `\u00a0` / `\u202f` из системных записей экрана (`Запись экрана — ...`) передаются массивом аргументов в `Process` без shell-инъекций.
* **Тумблер «Перемещать оригинал в Корзину»:** по умолчанию выключен, использует только системную Корзину macOS (`FileManager.trashItem`) и срабатывает строго после проверки готового MP4.

### 2. Расширение Google Chrome (`Side Panel` + вкладка)
* Открывается в **боковой панели Chrome** рядом с Telegram Web, Notion, Gmail или Google Drive и не закрывается, когда вы тянете файл из Finder.
* При желании разворачивается в полноценную вкладку одной кнопкой.
* Работает через фоновый Swift-мост `SlimVidBridge` (автозапуск `LaunchAgent`, `127.0.0.1:17842`, < 10 МБ RAM в простое): живой SSE-прогресс, сохранение в `~/Downloads`, **нативное копирование `.mp4` в буфер обмена (`⌘V` прямо в соседнюю вкладку)** и кнопка **«В Finder»**.
* Защита моста: биндится только на `127.0.0.1`, проверяет локальный 256-битный токен (`0600`) и принимает CORS-запросы исключительно с `Origin: chrome-extension://*`.

---

## 3 пресета без лишних крутилок

| Пресет | Горячая клавиша | Видео | Аудио | Когда выбирать |
|---|---|---|---|---|
| **Баланс** *(по умолчанию)* | `⌘1` | Родное разрешение, `-fps_mode passthrough`, `libx264 medium CRF 24`, `yuv420p` | `AAC 192k` (или `-an`, если звука нет) | Ежедневное сжатие записей экрана в 10–17 раз без видимой потери резкости текста |
| **Макс. качество** | `⌘2` | Родное разрешение, `-fps_mode passthrough`, `libx264 medium CRF 20`, `yuv420p` | `AAC 192k` / `-an` | Архив, монтаж, презентации и сложные градиенты |
| **Суперлёгкое (Web / Telegram)** | `⌘3` | Ширина до `1920px` (без апскейла), `-fpsmax 30` (24 fps остаётся 24 fps), `CRF 25` | `AAC 192k` / `-an` | Быстрая отправка в мессенджеры, документацию и баг-репорты |

Все пресеты используют `-movflags +faststart` (видео начинает воспроизводиться в браузере и Telegram мгновенно) и проставляют SDR-теги цвета `bt709 / tv` (через `setparams` + метаданные контейнера), чтобы QuickTime и Chrome показывали исходные оттенки.

---

## Быстрая установка на Mac (2 минуты)

### Требования
* macOS 14+ (Apple Silicon `arm64`)
* Apple Command Line Tools (`xcode-select --install`)
* Локальный FFmpeg через Homebrew:

```bash
brew install ffmpeg-full
```
*(Поддерживается автоматический fallback на `/opt/homebrew/bin/ffmpeg` и `/usr/local/bin/ffmpeg`.)*

### 1. Сборка и установка `SlimVid.app` + локального моста

```bash
git clone https://github.com/spohgeboq/SlimVid.git
cd SlimVid
./scripts/build_app.sh
```

Скрипт одним запуском:
1. Генерирует иконку `AppIcon.icns` и иконки для Chrome.
2. Компилирует релизные `arm64`-бинарники `SlimVid` и `SlimVidBridge`.
3. Собирает и подписывает `/Applications/SlimVid.app`.
4. Создаёт локальный токен авторизации и запускает фоновый сервис `com.nurkasym.slimvid.bridge` (`LaunchAgent`).

После этого **SlimVid** сразу доступен в `/Applications`, Spotlight и Dock.

### 2. Подключение расширения Google Chrome (10 секунд)

1. Откройте в Chrome `chrome://extensions/`.
2. Включите **«Режим разработчика»** (Developer mode) в правом верхнем углу.
3. Нажмите **«Загрузить распакованное расширение»** (Load unpacked) и выберите папку `chrome-extension` внутри склонированного репозитория.
4. Закрепите иконку **SlimVid** на панели расширений.

---

## Проверка и автотесты

Проект включает встроенный набор end-to-end тестов на реальном `ffmpeg-full` и `ffprobe` (кириллица, `\u00a0`, нечётные разрешения, все 3 пресета, `+faststart`, коллизии имён и очистка после отмены):

```bash
swift run SlimVidVerify
```

---

## Структура проекта

```text
SlimVid/
├── Package.swift                 # Swift 6 Package (SlimVidCore, SlimVid, SlimVidBridge, SlimVidVerify)
├── Sources/
│   ├── SlimVidCore/              # Общее ядро: FFmpegLocator, FFprobeService, CommandBuilder, ProgressParser, Runner
│   ├── SlimVid/                  # Нативный macOS GUI (SwiftUI + AppKit, Dock Drop, QuickLook, UserNotifications)
│   ├── SlimVidBridge/            # Локальный HTTP+SSE сервер (127.0.0.1:17842) + NSPasteboard / Finder
│   └── SlimVidVerify/            # Автоматические unit- и E2E-тесты пайплайна сжатия
├── chrome-extension/             # Расширение Chrome Manifest V3 (Side Panel + Tab UI)
├── Resources/
│   ├── Info.plist                # UTI видеоформатов, Dock Drop, параметры .app бандла
│   └── AppIconSource.png         # Исходник иконки приложения (1024×1024)
└── scripts/
    ├── generate_icon.swift       # Генератор .icns (macOS), PNG-иконок Chrome и docs/icon.png
    └── build_app.sh              # Единый скрипт сборки, подписи, установки и настройки LaunchAgent
```

---

## Лицензия

[MIT](LICENSE)
