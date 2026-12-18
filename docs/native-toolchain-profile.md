# Optional Windows native profile

Профиль windows-native-x64 нужен только проектам, которые собирают Windows
native-компоненту. Он не является обязательной зависимостью обычного проекта
1С, web-only проекта, Python-сервиса или Go-сервиса.

Проверка read-only и ничего не устанавливает, не меняет PATH, не распаковывает
SDK и не запускает сборку:

    pwsh -NoProfile -File .\scripts\native-toolchain-profile.ps1 -Profile windows-native-x64 -SdkZip $env:ITL_NATIVE_SDK_ZIP -SdkLock .\engine\component\sdk.lock.json -CMake $env:ITL_CMAKE -MSVC $env:ITL_MSVC_CL -Cargo $env:ITL_CARGO

Результат содержит mode=ready либо mode=unavailable, список отсутствующих
предпосылок, пути и версии инструментов, SHA-256 SDK и сверку каждого файла
из SDK lock. unavailable ограничивает только выбранный native-маршрут.
Автоматической установки или обхода проверки нет.

После ready workflow передаёт управление проектной команде сборки. Для PM5
это engine/build.ps1 -SdkZip <проверенный архив>. SDK ZIP не нужно коммитить
в Git. Его размещают в локальном или приватном artifact-хранилище и передают
профилю через переменную или явный путь.
