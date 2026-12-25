# The one 1C repository a transfer command may touch. A configuration branch keeps
# the project-level settings; an extension branch works with the component that owns
# its extension (openspec add-extension-repository-transfer). The target is computed
# from the existing settings once per command and is never stored or swapped into env.

$script:RepositoryTransferTarget = $null

function Get-RepositoryTransferTarget {
    if ($null -ne $script:RepositoryTransferTarget) { return $script:RepositoryTransferTarget }
    return [pscustomobject]@{
        kind = 'configuration'; componentId = ''; extensionName = ''; extensionArgs = @(); resultKind = 'cf'
        exportPath = Get-ExportPath
        repositoryUser = [string](Get-EnvValue -Name 'REPOSITORY_USER' -Default '')
    }
}

function Test-RepositoryTransferExtensionTarget { return ((Get-RepositoryTransferTarget).kind -ceq 'extension') }

function Get-RepositoryTransferInfoBase {
    # The project settings are read only when a step reaches the base.
    param([object]$Target = (Get-RepositoryTransferTarget))
    if ($Target.kind -ceq 'extension') { return [pscustomobject]@{ kind = $Target.infoBaseKind; path = $Target.infoBasePath } }
    return [pscustomobject]@{ kind = Get-InfoBaseKind; path = Get-SourceInfoBasePath }
}

function Get-RepositoryTransferRepositoryPath {
    $target = Get-RepositoryTransferTarget
    if ($target.kind -ceq 'extension') { return [string]$target.repositoryPath }
    return (Get-RepositoryPath)
}

function Get-ItlExtensionBaseRepositoryKeys {
    # 1C binds one repository user to one infobase, so every further infobase of
    # the extension has its own user.
    param([Parameter(Mandatory)][string]$ComponentId, [Parameter(Mandatory)][string]$ConfigurationId)
    $prefix = "COMPONENT_$([regex]::Replace("$ComponentId`_FOR_$ConfigurationId".ToUpperInvariant(), '[^A-Z0-9]', '_'))_REPOSITORY"
    return [pscustomobject]@{ path = "${prefix}_PATH"; user = "${prefix}_USER"; password = "${prefix}_PASSWORD" }
}

function Read-ItlRepositorySettings {
    # A worktree created before the storage was configured has an older .dev.env;
    # the main folder owns the current values.
    param([Parameter(Mandatory)][object]$Keys)

    $read = {
        [pscustomobject]@{
            path = [string](Get-EnvValue -Name $Keys.path -Default ''); user = [string](Get-EnvValue -Name $Keys.user -Default '')
            password = [string](Get-EnvValue -Name $Keys.password -Default '')
        }
    }
    $settings = & $read
    if (-not $settings.user) {
        $mainRoot = Get-MainWorktreePath
        if ((Get-FullPathNormalized $mainRoot) -ne (Get-FullPathNormalized $script:ProjectRoot)) {
            $settings = Invoke-InProjectContext -Root $mainRoot -ScriptBlock $read
        }
    }
    return $settings
}

function Get-ItlComponentRepositorySettings {
    param([Parameter(Mandatory)][object]$Component)

    $keys = Get-ItlComponentRepositoryKeys -ComponentId $Component.componentId
    $settings = Read-ItlRepositorySettings -Keys $keys
    $declared = [string]$Component.repositoryPath
    if (-not $declared) { $declared = [string]$Component.repository }
    if (-not $settings.path) { $settings.path = $declared }
    elseif ($declared -and $settings.path.Replace('/', '\').TrimEnd('\') -ine $declared.Replace('/', '\').TrimEnd('\')) {
        throw "ITL_COMPONENT_STORAGE_REPOSITORY_MISMATCH: component '$($Component.componentId)' declares repository '$declared', but $($keys.path) names '$($settings.path)'. Correct one of them, then repeat the action."
    }
    $missing = @(if (-not $settings.path) { $keys.path }; if (-not $settings.user) { $keys.user })
    if ($missing.Count) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Откройте component-page и укажите адрес и пользователя хранилища компонента '$($Component.componentId)', затем повторите ту же команду. Пароль сохранится в .dev.env главной папки."
        throw "REPOSITORY_TRANSFER_NOT_CONFIGURED: component '$($Component.componentId)' has no value for $($missing -join ', ') in .dev.env."
    }
    return $settings
}

function Get-ItlComponentSourceInfoBase {
    # The source base of a component; the main configuration keeps the project settings.
    param([Parameter(Mandatory)][object]$Component)

    $primary = Get-ItlPrimaryComponent
    if ($null -ne $primary -and $primary.componentId -ceq $Component.componentId) {
        return [pscustomobject]@{ componentId = [string]$Component.componentId; infoBaseKind = Get-InfoBaseKind; infoBasePath = Get-SourceInfoBasePath }
    }
    $path = [string]$Component.sourceInfoBasePath
    if (-not $path -and $Component.sourceProvider -ceq 'onec-storage') { $path = [string]$Component.infoBasePath }
    if (-not $path -and $Component.sourceServerName -and $Component.sourceInfoBaseName) {
        $path = "Srvr=`"$($Component.sourceServerName)`";Ref=`"$($Component.sourceInfoBaseName)`";"
    }
    if (-not $path) { return $null }
    $kind = $(if ($path -match '(?i)^\s*(?:Srvr|Ref)\s*=') { 'server' } else { 'file' })
    if ($kind -ceq 'file') { $path = [IO.Path]::GetFullPath([IO.Path]::Combine((Get-MainWorktreePath), $path)) }
    return [pscustomobject]@{ componentId = [string]$Component.componentId; infoBaseKind = $kind; infoBasePath = $path }
}

function Get-RepositoryTransferBaseUserHint {
    param([string]$ComponentId, [string]$ConfigurationId)
    $keys = Get-ItlExtensionBaseRepositoryKeys -ComponentId $ComponentId -ConfigurationId $ConfigurationId
    return "нужен свой пользователь хранилища для этой базы: укажите $($keys.user) и $($keys.password) в .dev.env главной папки либо получите версию через Конфигуратор"
}

function Get-RepositoryTransferInfoBases {
    # The base that commits, then the other bases that receive the same version.
    param([Parameter(Mandatory)][object]$Component)

    $id = [string]$Component.componentId
    $appliesTo = @(@((Get-ItlProjectComponentProducts)[$id].appliesTo) | Where-Object { $_ })
    $configurations = @(foreach ($target in $appliesTo) {
        $configuration = Resolve-ItlProjectComponent -ComponentId $target
        [pscustomobject]@{ componentId = $target; base = Get-ItlComponentSourceInfoBase -Component $configuration }
    })
    $working = Get-ItlComponentSourceInfoBase -Component $Component
    if ($null -eq $working) {
        $primary = Get-ItlPrimaryComponent
        $known = @($configurations | Where-Object { $null -ne $_.base })
        $main = @($known | Where-Object { $null -ne $primary -and $_.componentId -ceq $primary.componentId })
        if ($main.Count) { $working = $main[0].base }
        elseif ($known.Count -eq 1) { $working = $known[0].base }
        elseif (-not $appliesTo.Count) { $working = [pscustomobject]@{ componentId = ''; infoBaseKind = Get-InfoBaseKind; infoBasePath = Get-SourceInfoBasePath } }
        else {
            $options = @($known | ForEach-Object { "$($_.componentId): $($_.base.infoBasePath)" })
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Укажите базу, где расширение подключено к своему хранилищу: component-set с полем sourceInfoBasePath компонента '$id'. Затем повторите команду.$(if ($options.Count) { ' Известные базы: ' + ($options -join '; ') + '.' })"
            throw "REPOSITORY_TRANSFER_BASE_UNKNOWN: component '$id' has no sourceInfoBasePath, and its configurations do not name one working base."
        }
    }
    $workingKey = [string](Get-OneCInfoBaseIdentity -InfoBaseKind $working.infoBaseKind -InfoBasePath $working.infoBasePath).key
    $seen = @{ $workingKey = $true }
    $others = @(foreach ($configuration in $configurations) {
        if ($null -eq $configuration.base) {
            [pscustomobject]@{ componentId = $configuration.componentId; infoBaseKind = ''; infoBasePath = ''; status = 'unknown'; detail = 'адрес исходной базы не указан' }
            continue
        }
        $key = [string](Get-OneCInfoBaseIdentity -InfoBaseKind $configuration.base.infoBaseKind -InfoBasePath $configuration.base.infoBasePath).key
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        [pscustomobject]@{ componentId = $configuration.componentId; infoBaseKind = $configuration.base.infoBaseKind; infoBasePath = $configuration.base.infoBasePath; status = 'pending'
            detail = $(if (-not (Read-ItlRepositorySettings -Keys (Get-ItlExtensionBaseRepositoryKeys -ComponentId $id -ConfigurationId $configuration.componentId)).user) { Get-RepositoryTransferBaseUserHint -ConfigurationId $configuration.componentId -ComponentId $id } else { '' }) }
    })
    return [pscustomobject]@{ working = $working; others = $others; appliesTo = $appliesTo }
}

function New-RepositoryTransferExtensionTarget {
    param([Parameter(Mandatory)][object]$State)

    # Without components there is no repository to choose, whatever the branch state is.
    $component = $null
    $extensionName = [string](Get-StateValue -State $State -Name 'extensionName' -Default '')
    $exportPath = ''
    if (Test-ItlDeclaredComponents) {
        $extensionName = Require-DevBranchExtensionName -State $State
        Assert-SingleManagedExtensionArtifact -State $State
        $exportPath = Get-DevBranchExtensionExportPath -State $State
        $component = @(Get-ItlProjectComponents | Where-Object { Test-ItlComponentOwnsPath -Component $_ -ProjectPath $exportPath }) | Select-Object -First 1
    }
    if ($null -eq $component) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Опишите расширение как компонент с источником onec-storage и его хранилищем: component-page. Затем повторите команду. Готовый CFE из /itl-result можно поместить и через Конфигуратор."
        throw "REPOSITORY_TRANSFER_EXTENSION_UNSUPPORTED: extension '$extensionName' in '$exportPath' is not a declared component with its own repository."
    }
    $id = [string]$component.componentId
    if ($ComponentId -and $ComponentId -cne $id) {
        throw "REPOSITORY_TRANSFER_COMPONENT_BRANCH: this branch changes only component '$id'. Repeat the command without -ComponentId, or open the branch of component '$ComponentId'."
    }
    if ($component.sourceProvider -cne 'onec-storage') { throw (Get-ItlStorageRouteProblem -Component $component) }
    $settings = Get-ItlComponentRepositorySettings -Component $component
    $bases = Get-RepositoryTransferInfoBases -Component $component
    if (Test-ItlProtectedInfoBase -InfoBaseKind $bases.working.infoBaseKind -InfoBasePath $bases.working.infoBasePath) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Укажите отдельную базу, подключённую к хранилищу расширения: component-set с полем sourceInfoBasePath компонента '$id'. Затем повторите команду."
        throw "ITL_BASE_WORKPLACE_PROTECTED: '$($bases.working.infoBasePath)' is the user's own working base. Nothing was started."
    }
    return [pscustomobject]@{
        kind = 'extension'; componentId = $id; extensionName = $extensionName; extensionArgs = @('-Extension', $extensionName); resultKind = 'cfe'
        exportPath = $exportPath
        infoBaseKind = $bases.working.infoBaseKind; infoBasePath = $bases.working.infoBasePath
        repositoryPath = $settings.path; repositoryUser = $settings.user; repositoryPassword = $settings.password
        appliesTo = @($bases.appliesTo); otherBases = @($bases.others)
    }
}

function Select-RepositoryTransferTarget {
    # Runs before the first 1C launch. Returns whether the target is an extension.
    param([Parameter(Mandatory)][object]$State)

    $script:RepositoryTransferTarget = $null
    if ((Get-DevBranchKind -State $State) -cne 'extension') { return $false }
    $script:RepositoryTransferTarget = New-RepositoryTransferExtensionTarget -State $State
    return $true
}

function Invoke-RepositoryTransferTargetDesigner {
    # Every transfer launch against a base of the target.
    param([Parameter(Mandatory)][string[]]$DesignerArgs, [switch]$Repository, [object]$Target = (Get-RepositoryTransferTarget))

    $arguments = if ($Repository) { (New-RepositoryConnectionArgs -Target $Target) + $DesignerArgs } else { $DesignerArgs }
    $base = Get-RepositoryTransferInfoBase -Target $Target
    if ($Target.kind -cne 'extension') {
        Invoke-Designer -InfoBasePath $base.path -InfoBaseKind $base.kind -DesignerArgs $arguments | Out-Null
        return
    }
    $failure = $null
    try { Invoke-Designer -InfoBasePath $base.path -InfoBaseKind $base.kind -DesignerArgs $arguments | Out-Null }
    catch { $failure = $_ }
    $log = if ($script:LastLogPath -and (Test-Path -LiteralPath $script:LastLogPath -PathType Leaf)) { Read-Utf8Text -Path $script:LastLogPath } else { '' }
    # /UpdateDBCfg reports a missing extension with exit code 0.
    if ($log -match 'расширение конфигурации .*не найдено') {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Загрузите расширение '$($Target.extensionName)' в базу '$($Target.infoBasePath)' и подключите его к хранилищу '$($Target.repositoryPath)' в Конфигураторе либо исправьте sourceInfoBasePath компонента '$($Target.componentId)' через component-set. Затем повторите ту же команду."
        throw "REPOSITORY_TRANSFER_EXTENSION_MISSING: extension '$($Target.extensionName)' was not found in '$($Target.infoBasePath)'."
    }
    if ($null -eq $failure) { return }
    if ($log -match 'Пользователь существующей связи отличается') {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Укажите пользователя хранилища, которым подключено расширение '$($Target.extensionName)' в базе '$($Target.infoBasePath)': component-page компонента '$($Target.componentId)'. Не подключайте одного пользователя к двум базам: первая потеряет связь с хранилищем. Затем повторите ту же команду."
        throw "REPOSITORY_TRANSFER_USER_MISMATCH: extension '$($Target.extensionName)' in '$($Target.infoBasePath)' is connected to its repository by another user than '$($Target.repositoryUser)'."
    }
    if ($log -match 'связан[ао]? с другим хранилищем|не связана с хранилищем') {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Проверьте адрес хранилища компонента '$($Target.componentId)' на странице component-page и подключение расширения '$($Target.extensionName)' в базе '$($Target.infoBasePath)'. Ожидается хранилище '$($Target.repositoryPath)'. Затем повторите ту же команду."
        throw "REPOSITORY_TRANSFER_STORAGE_MISMATCH: extension '$($Target.extensionName)' in '$($Target.infoBasePath)' is not connected to this repository."
    }
    if ($Repository -and $log -match '(?i)не идентифицирован|неправильн\S* (?:имя|пароль)|неверн\S* (?:имя|пароль)|не прошел аутентификацию|ошибка аутентификации') {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Исправьте пользователя или пароль хранилища компонента '$($Target.componentId)' на странице component-page и повторите ту же команду."
        throw "REPOSITORY_TRANSFER_LOGIN_REJECTED: the repository of component '$($Target.componentId)' rejected user '$($Target.repositoryUser)'."
    }
    throw $failure
}

function Test-RepositoryTransferApplicability {
    # Exit code and /DumpResult stay zero for an unsuitable extension, so the
    # verdict comes from the log. A configuration nobody could check is not passed.
    param([Parameter(Mandatory)][string]$InfoBaseKind, [Parameter(Mandatory)][string]$InfoBasePath, [string]$ComponentId, [string]$WorkRoot,
        [string]$User = (Get-EnvValue -Name 'IB_USER'), [string]$Password = (Get-EnvValue -Name 'IB_PASSWORD'))

    $target = Get-RepositoryTransferTarget
    $status = 'unchecked'
    try {
        $check = Invoke-PlatformGate6NativeCheck -InfoBasePath $InfoBasePath -InfoBaseKind $InfoBaseKind -User $User -Password $Password `
            -Arguments (@('/CheckCanApplyConfigurationExtensions') + $target.extensionArgs) -ResultPath (Join-Path $WorkRoot "applicability-$([guid]::NewGuid().ToString('N').Substring(0, 8)).txt")
        $status = $(if ($check.verdict.passed) { 'passed' } else { 'failed' })
        $detail = $(if ($status -ceq 'failed') { ((Read-Utf8Text -Path $check.logPath) -replace '\s+', ' ').Trim() } else { '' })
        if ($status -ceq 'failed' -and -not $detail) { $detail = @($check.verdict.reasons) -join '; ' }
    } catch { $detail = $_.Exception.Message }
    return [pscustomobject]@{ componentId = $ComponentId; status = $status; detail = [string]$detail }
}

function Get-RepositoryTransferApplicability {
    # The candidate in every configuration it applies to, without touching a source base.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$CfePath, [string]$WorkRoot)

    $target = Get-RepositoryTransferTarget
    $primary = Get-ItlPrimaryComponent
    $ids = @($target.appliesTo)
    if (-not $ids.Count) { $ids = @('') }
    foreach ($id in $ids) {
        if (-not $id -or ($null -ne $primary -and $primary.componentId -ceq $id)) {
            Test-RepositoryTransferApplicability -InfoBaseKind $State.infoBaseKind -InfoBasePath $State.devBranchInfoBasePath -ComponentId $id -WorkRoot $WorkRoot
            continue
        }
        $configuration = Resolve-ItlProjectComponent -ComponentId $id
        $extension = Resolve-ItlProjectComponent -ComponentId $target.componentId
        $contour = @(Get-AuxiliaryContourDefinitions | Where-Object {
            (Test-ItlComponentOwnsPath -Component $configuration -ProjectPath $_.configurationPath) -and
            @($_.extensions | Where-Object { Test-ItlComponentOwnsPath -Component $extension -ProjectPath $_.path }).Count
        }) | Select-Object -First 1
        if ($null -eq $contour) {
            [pscustomobject]@{ componentId = $id; status = 'unchecked'; detail = 'нет контура с этой конфигурацией и расширением; создайте его через configure-auxiliary-contour и повторите prepare' }
            continue
        }
        try {
            $connection = try { (Assert-AuxiliaryContourReady -Contour $contour -Operation 'repository-transfer').connection }
                catch {
                    if ($_.Exception.Message -notmatch '^ITL_AUXILIARY_INFOBASE_NOT_READY') { throw }
                    Import-AuxiliaryExtensionCandidate -Contour $contour -ExtensionName $target.extensionName -CfePath $CfePath
                }
        } catch {
            $detail = if ($_.Exception.Message -match '^ITL_AUXILIARY_INFOBASE_NOT_READY') { "контур '$($contour.name)' не содержит текущую конфигурацию; выполните update-auxiliary-contour -AuxiliaryContourName $($contour.name) и повторите prepare" }
                else { "расширение не загружено в контур '$($contour.name)': $($_.Exception.Message)" }
            [pscustomobject]@{ componentId = $id; status = 'unchecked'; detail = $detail }
            continue
        }
        Test-RepositoryTransferApplicability -InfoBaseKind $connection.kind -InfoBasePath $connection.path -ComponentId $id -WorkRoot $WorkRoot -User $connection.user -Password $connection.password
    }
}

function Get-RepositoryTransferOpenApplicability {
    param([object]$Record)
    return @(@(Get-RepositoryTransferValue -Record $Record -Name 'applicability' -Default @()) | Where-Object { $_.status -cne 'passed' })
}

function Assert-RepositoryTransferApplicabilityAccepted {
    param([Parameter(Mandatory)][Collections.IDictionary]$Record)

    $open = @(Get-RepositoryTransferOpenApplicability -Record $Record)
    if (-not $open.Count -or $Record['asIs']) { return }
    if ($RepositoryTransferAsIs -and $RepositoryTransferDecidedBy -ceq 'human') {
        $Record['applicabilityDecision'] = "принято как есть: human, $((Get-Date).ToString('o'))"
        return
    }
    Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'applicability') -join "`n")
    throw "REPOSITORY_TRANSFER_TARGETS_UNCHECKED: $(@($open | ForEach-Object { "$($_.componentId) - $($_.status): $($_.detail)" }) -join '; ')."
}

function Test-RepositoryTransferApplicabilityCarried {
    # A kept approval covers only the open verdicts that a human accepted with it.
    param([Parameter(Mandatory)][object]$Approval, [Parameter(Mandatory)][Collections.IDictionary]$Record)

    if ($Record['asIs']) { return $true }
    $accepted = @(Get-RepositoryTransferValue -Record $Approval -Name 'applicability' -Default @())
    foreach ($item in @(Get-RepositoryTransferOpenApplicability -Record $Record)) {
        if (-not @($accepted | Where-Object { $_.componentId -ceq $item.componentId -and $_.status -ceq $item.status -and [string]$_.detail -ceq [string]$item.detail }).Count) { return $false }
    }
    return $true
}

function Update-RepositoryTransferExtensionMaster {
    # Captures only the extension folder: src/cf and the branch seed stay as they are.
    param([Parameter(Mandatory)][object]$State)

    $target = Get-RepositoryTransferTarget
    $mainRoot = [string](Get-StateValue -State $State -Name 'mainWorktreePath' -Default '')
    if (-not $mainRoot) { $mainRoot = Get-MainWorktreePath }
    Restart-Agent1cFromMainWorktreeIfNeeded -MainWorktreePath $mainRoot
    Set-RunStage -Stage 'repository-transfer.master' -Detail "Capturing extension '$($target.extensionName)' into master."
    Invoke-InProjectContext -Root $mainRoot -ScriptBlock {
        Assert-CleanGit
        Checkout-Master
        Clear-DevBranchContext
        $dump = Export-ExtensionToProject -InfoBasePath $target.infoBasePath -InfoBaseKind $target.infoBaseKind -ExtensionName $target.extensionName -ExportPath $target.exportPath
        Commit-AuthoritativeExportPathIfChanged -Message "sync: capture extension $($target.extensionName) from its repository base" -ExportPath $dump.exportPath -ExportPathOnly | Out-Null
    }
}

function Assert-RepositoryTransferExtensionMasterCurrent {
    # /itl-refresh does not read extension repositories, so this step also receives
    # the version that master lacks. The branch then has to take it from master.
    param([Parameter(Mandatory)][object]$State, [int]$LatestVersion, [string]$WorkRoot)

    $target = Get-RepositoryTransferTarget
    $version = @(Get-RepositoryTransferVersions -From $LatestVersion -To $LatestVersion -WorkRoot $WorkRoot) | Select-Object -First 1
    if ($null -eq $version) { throw "REPOSITORY_TRANSFER_HISTORY_UNREADABLE: version $LatestVersion is missing from the history report." }
    $master = Get-MasterBranch
    $captured = Get-RepositoryTransferGitLine log -1 --format=%cI $master -- $target.exportPath
    if (-not $captured -or [datetimeoffset]::Parse($captured).LocalDateTime -lt (Get-RepositoryTransferVersionTime -Version $version)) {
        $probe = Invoke-RepositoryTransferCompare -FirstVersion $LatestVersion -ReportPath (Join-Path $WorkRoot 'master-probe.txt')
        if (-not $probe.empty) {
            Set-RunStage -Stage 'repository-transfer.receive-unlocked' -Detail "Receiving repository version $LatestVersion of '$($target.extensionName)'."
            Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryUpdateCfg', '-force') + $target.extensionArgs) | Out-Null
            $probe = Invoke-RepositoryTransferCompare -FirstVersion $LatestVersion -ReportPath (Join-Path $WorkRoot 'master-probe.txt')
            if (-not $probe.empty) {
                Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'source-changed') -join "`n")
                throw "REPOSITORY_TRANSFER_FOREIGN_CHANGES: the source infobase differs from repository version $LatestVersion. Report: $($probe.path)"
            }
            Invoke-RepositoryTransferDesigner -DesignerArgs (@('/UpdateDBCfg') + $target.extensionArgs) | Out-Null
        }
        Update-RepositoryTransferExtensionMaster -State $State
    }
    if (Test-RepositoryTransferGit merge-base --is-ancestor $master HEAD) { return }
    Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Run /itl-refresh, then /itl-check, /itl-result and the transfer command again.'
    throw "REPOSITORY_TRANSFER_BRANCH_BEHIND_REPOSITORY: the branch does not contain the current master with repository version $LatestVersion."
}

function Update-RepositoryTransferOtherBases {
    # The version already exists. A base that fails is reported and repeated alone.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][Collections.IDictionary]$Record, [string]$WorkRoot)

    $target = Get-RepositoryTransferTarget
    foreach ($base in @(Get-RepositoryTransferValue -Record $Record -Name 'otherBases' -Default @())) {
        if ($base.status -cnotin @('pending', 'failed')) { continue }
        Set-RunStage -Stage 'repository-transfer.other-bases' -Detail "Receiving version $($Record['committedVersion']) in the base of '$($base.componentId)'."
        if (Test-ItlProtectedInfoBase -InfoBaseKind $base.infoBaseKind -InfoBasePath $base.infoBasePath) {
            $base.status = 'skipped'
            $base.detail = 'это ваша собственная рабочая база; получите версию в ней через Конфигуратор'
            Save-RepositoryTransferRecord -State $State -Record $Record
            continue
        }
        try {
            $other = $target.PSObject.Copy()
            $other.infoBaseKind = $base.infoBaseKind
            $other.infoBasePath = $base.infoBasePath
            $login = Read-ItlRepositorySettings -Keys (Get-ItlExtensionBaseRepositoryKeys -ComponentId $target.componentId -ConfigurationId $base.componentId)
            # The user of the working base cannot be used: 1C would refuse it or move its binding.
            if (-not $login.user) { throw (Get-RepositoryTransferBaseUserHint -ComponentId $target.componentId -ConfigurationId $base.componentId) }
            $other.repositoryUser = $login.user
            $other.repositoryPassword = $login.password
            Invoke-RepositoryTransferTargetDesigner -Target $other -Repository -DesignerArgs (@('/ConfigurationRepositoryUpdateCfg', '-force') + $target.extensionArgs)
            Invoke-RepositoryTransferTargetDesigner -Target $other -DesignerArgs (@('/UpdateDBCfg') + $target.extensionArgs)
            $check = Test-RepositoryTransferApplicability -InfoBaseKind $base.infoBaseKind -InfoBasePath $base.infoBasePath -ComponentId $base.componentId -WorkRoot $WorkRoot
            $base.status = $(if ($check.status -ceq 'passed') { 'updated' } else { 'failed' })
            $base.detail = $(if ($check.status -ceq 'passed') { '' } else { "версия получена, применимость: $($check.detail)" })
        } catch {
            $base.status = 'failed'
            $base.detail = $_.Exception.Message
        }
        Save-RepositoryTransferRecord -State $State -Record $Record
    }
}

function Get-RepositoryTransferUnfinishedBases {
    param([object]$Record)
    return @(@(Get-RepositoryTransferValue -Record $Record -Name 'otherBases' -Default @()) | Where-Object { $_.status -cin @('pending', 'failed') })
}

function Get-RepositoryTransferTargetLines {
    param([object]$Record)
    if (-not (Get-RepositoryTransferValue -Record $Record -Name 'extensionName' -Default '')) { return }
    "- Расширение: $($Record.extensionName) (компонент $($Record.componentId))"
    "- Рабочая база: $($Record.sourceInfoBasePath)"
    "- Хранилище: $($Record.repositoryPath)"
    foreach ($item in @(Get-RepositoryTransferValue -Record $Record -Name 'applicability' -Default @())) {
        $verdict = switch ([string]$item.status) { 'passed' { 'подходит' } 'failed' { 'не подходит' } default { 'не проверено' } }
        "- Конфигурация $(if ($item.componentId) { $item.componentId } else { 'ветки' }): $verdict$(if ($item.detail) { ". $($item.detail)" })"
    }
    $decision = [string](Get-RepositoryTransferValue -Record $Record -Name 'applicabilityDecision' -Default '')
    if ($decision) { "- Решение по применимости: $decision" }
    foreach ($base in @(Get-RepositoryTransferValue -Record $Record -Name 'otherBases' -Default @())) {
        $verdict = switch ([string]$base.status) { 'updated' { 'версия получена' } 'failed' { 'не обновлена' } 'unknown' { 'не будет обновлена' } 'skipped' { 'не обновлялась' } default { 'получит помещённую версию' } }
        "- Другая база ($($base.componentId))$(if ($base.infoBasePath) { ": $($base.infoBasePath)" }): $verdict$(if ($base.detail) { ". $($base.detail)" })"
    }
}
