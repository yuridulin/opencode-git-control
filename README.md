# Git Control for OpenCode Rune

Локальный Git-клиент (граф коммитов в духе VS Code Git Graph, дерево локальных и удалённых веток в духе SmartGit, стейджинг/коммит и нативный просмотр диффов через `ui.diffView`) в виде Luau-плагина для [OpenCode Rune](https://github.com/anomalyco/opencode-rune).

## Возможности

- **Граф коммитов (`Graph`)** — цветной ветвящийся SVG-граф с виртуализацией, шапка колонок (Сообщение / Автор / Дата / Хэш), бейджи `HEAD` / локальных / удалённых веток / тегов, поиск по коммитам/авторам/веткам, переключение «Все ветки / Текущая», пагинация «Загрузить ещё», детали коммита и кликабельный список файлов с диффом.
- **Ветки (`Branches`)** — локальные ветки с `upstream` и счётчиками `↑N ↓M`, удалённые ветки, сгруппированные по remote; переключение (включая remote → local `--track`), создание, переименование, удаление (`-d` / `-D`), merge и fast-forward merge, «забрать из ветки» (fetch + merge), «забрать входящие» в **не текущую** ветку из её `upstream` без переключения (fetch + fast-forward ref), **push с выбором remote при нескольких remotes**.
- **Изменения (`Changes`)** — баннер `MERGE_HEAD` с кнопкой прерывания merge, поле коммита (`Ctrl+Enter`) с опцией `Amend`, секции Conflicts / Staged / Unstaged, переключатель **дерево / плоский список** (запоминается), чекбоксы stage/unstage у каждого файла и папки, массовый stage/unstage, discard.
- **Просмотр диффа** — использует встроенный в Rune нативный GPU `ui.diffView` через `Diff:FromFiles` (Split / Unified, развернуть контекст, открыть файл).
- **Компактная шапка панели** — ветка, счётчики `↑N ↓M` и действия fetch/pull/push/refresh перенесены в строку вкладок, без отдельной пустой панели сверху.
- **Быстрые кнопки в шапке сессии** — прямые кнопки **Git**, **Файлы** и **Браузер** в `session.header` (открывают/переключают панели в один клик через `mode = "select"` без затирания чужих вкладок).
- **Команды и шорткаты** — `Ctrl+Alt+G` (`Cmd+Alt+G` на macOS) открывает панель Git, плюс команды `Git: Fetch`, `Git: Pull`, `Git: Push`, `Git: Switch branch…` в Command Palette.

## Требования

- **OpenCode Rune `0.0.0-dev-513`+** (поддержка plugin contract `1.15`, `ui.diffView` с `Diff:FromFiles`, `ui.splitPane`, `onContextMenu`).
- Установленный `git` в `PATH`.

## Установка (Windows)

```powershell
# Подключить плагин через junction в %APPDATA%\rune-opencode\plugins\git-control
.\install.ps1

# Или скопировать вместо junction
.\install.ps1 -Copy

# Удалить
.\install.ps1 -Uninstall
```

## Разработка с hot-reload

```powershell
.\dev.ps1
```

Скрипт запускает OpenCode Rune с `--plugin-dir .\plugin --plugin-hot`. Любое сохранение `.luau`-файлов подхватывается без перезапуска приложения.

## Структура

```text
plugin/
├── plugin.toml          # Манифест плагина (contract 1.15)
├── init.luau            # Точка входа, панель, команды, подписки
├── git.luau             # Обёртка над git CLI (Process:RunAsync)
├── graph.luau           # Раскладка дорожек графа + генератор SVG
├── state.luau           # Состояние репозиториев, кэш SVG и DiffDocument
├── actions.luau         # Операции Git, диалоги, выбор remote, тосты
├── view_graph.luau      # Вкладка «Граф» + детали коммита
├── view_branches.luau   # Вкладка «Ветки» (Local + Remotes)
├── view_changes.luau    # Вкладка «Изменения» + коммит + конфликты
├── view_diff.luau       # Обёртка над встроенным ui.diffView
├── icons/*.svg          # Иконки плагина (currentColor)
└── locales/{ru,en}.json # Локализация RU / EN
```
