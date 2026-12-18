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

Если локального ZIP нет, его можно явно получить из закреплённого asset lock:

    pwsh -NoProfile -File .\scripts\native-toolchain-profile.ps1 -Profile windows-native-x64 -SdkLock .\tests\fixtures\native-toolchain\sdk.lock.json -AcquireSdk -SdkCache "$env:LOCALAPPDATA\ITL\native-sdk" -AllowInsecureHttp

`-AcquireSdk` остаётся явным opt-in. Для HTTPS используется общий immutable
download owner, а для внутреннего GitLab с HTTP требуется отдельный
`-AllowInsecureHttp`. Архив сначала загружается во временный файл, затем
проверяется SHA-256 и атомарно помещается в кэш. При отсутствии сети профиль
возвращает `unavailable`, а локальный `-SdkZip` по-прежнему работает.

После ready workflow передаёт управление проектной команде сборки. Для PM5
это engine/build.ps1 -SdkZip <проверенный архив>. SDK ZIP не нужно коммитить
в основной workflow-репозиторий. В текущем lock он опубликован в приватном
GitLab-проекте `workflow-artifacts-native` как release
`native-sdk-8.3.27.2342`, с SHA-256
`7beffc244191d0535cb8fb4ffe926499600d43a84e183002df6daba4e1d00850`.
