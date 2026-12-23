# cmux-kit

Оформление и расширения для cmux NEXT на macOS.

- `themes/` — GitHub Dark Halftone на базе GitHub Dark Default. Активный фон — `github-asymmetric.png`. Остальные PNG — варианты.
- `agent-pane/` — CSS чата и блоков кода.
- `sidebar/` — расширение `local/customize` с рабочими пространствами, проектами и недавними чатами.
- `monitor/` — загрузка CPU, использование памяти и синхронизация фокуса. Скрипт рассчитан на cmux NIGHTLY в /Applications.

## Работа с установленным cmux

Для установки нужен системный Python 3. Из корня проекта выполните

```sh
./scripts/install.sh --check
./scripts/install.sh
./scripts/install.sh --check
```

Проверка выводит отличающиеся пути и возвращает код 1 при расхождениях. Перед установкой сохраните нужные локальные изменения. Установка заменяет одноимённые файлы в `~/.config/cmux-next/{themes,agent-pane,customize}`. Другие файлы остаются на месте. Автосинхронизации нет.

Чтобы дополнительно закрепить проект по имени папки, запишите имя одной строкой в `.local/pinned-project` до установки. Эта папка исключена из Git.

## На новом Mac

После копирования выберите тему и сайдбар в совместимой версии cmux NEXT

```sh
cmux settings set appearance.themeFile github-halftone
cmux settings set sidebar.workspaceListApp local/customize
cmux settings validate
cmux settings reload-configuration
```

Установщик оставляет настройки приложения и службы launchd без изменений. Для запуска монитора вручную в отдельном терминале выполните

```sh
/usr/bin/python3 -B ~/.config/cmux-next/customize/monitor.py
```

Если монитор уже запущен через launchd, второй экземпляр не нужен.
