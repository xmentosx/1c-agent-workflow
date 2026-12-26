# Loaded by the task completion tests after the helper: one project with a development branch.
function Write-FixtureFile { param([string]$Root, [string]$Path, [string]$Text = 'x')
    $full = Join-Path $Root $Path
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $full))
    [IO.File]::WriteAllText($full, $Text, [Text.UTF8Encoding]::new($false))
}
# The real name of the person at this computer is neither read nor changed.
$script:Employee = 'Иванова Анна'
function Get-ItlEmployeeName { return $script:Employee }
# A main folder and one development branch in real worktrees whose paths hold a space and Cyrillic.
function New-TaskProject {
    param([string]$Completion = $MantisRules)
    $base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 6))
    $main = Join-Path $base 'Проект с пробелом'
    $tree = Join-Path $base 'Ветка задачи'
    Write-FixtureFile $main '.agent-1c/project.json' "{ `"schemaVersion`": 1, `"completion`": $Completion }"
    Write-FixtureFile $main '.gitignore' ".agent-1c/completion/`n.agent-1c/dev-branches/`n.agent-1c/locks/`n.dev.env`n"
    foreach ($file in 'Catalogs/Товары.xml', 'Catalogs/Товары/Ext/Help.xml', 'Catalogs/Товары/Ext/Help/ru.html', 'Documents/Заказ.xml', 'Documents/Заказ/Ext/ObjectModule.bsl', 'CommonModules/Общий/Ext/Module.bsl') { Write-FixtureFile $main "src/cf/$file" }
    foreach ($arguments in @(@('init', '-b', 'master'), @('config', 'user.email', 'fixture@example.test'), @('config', 'user.name', 'Fixture'), @('add', '.'), @('commit', '-m', 'base'), @('worktree', 'add', '-b', 'itldev/задача', $tree))) { $null = Invoke-RepositoryGit $main $arguments }
    $script:ProjectRoot = $tree
    $script:Config = "{ `"schemaVersion`": 1, `"completion`": $Completion }" | ConvertFrom-Json
    $commit = (Invoke-RepositoryGit $main @('rev-parse', 'HEAD')).stdout.Trim()
    $null = Save-DevBranchState -SafeDevBranchName (ConvertTo-SafeName 'задача') -ProjectRootOverride $tree -State @{ devBranchName = 'задача'; safeDevBranchName = (ConvertTo-SafeName 'задача'); devBranch = 'itldev/задача'; worktreePath = $tree; createdWithWorktree = $true; initializationStatus = 'ready' }
    return [pscustomobject]@{ main = $main; tree = $tree; commit = $commit; records = (Join-Path $main '.agent-1c/completion') }
}
function Invoke-TaskStep {
    param([string]$Step = '', [hashtable]$With = @{})
    $DevBranchName = ''; $ComponentId = ''; $Force = $false
    $TaskCompletionStep = $Step
    foreach ($name in 'TaskEmployee', 'TaskIssue', 'TaskTitle', 'TaskText', 'TaskFile', 'TaskMantisSkipped', 'TaskItem', 'TaskResult', 'ApprovalDelivery', 'ApprovalKb', 'ApprovalMantis') { Set-Variable -Name $name -Value ([string]$With[$name]) }
    $TaskMantisProject = [int]$With['TaskMantisProject']
    if ($With.ContainsKey('Force')) { $Force = $With.Force }
    if ($With.ContainsKey('ComponentId')) { $ComponentId = $With.ComponentId }
    $script:RunUserReport = ''; $script:RunRequiredAction = ''
    Invoke-ItlTaskCompletion 6> $null | Out-Null
    return $script:RunUserReport
}
# What the branch or, without it, the issue has recorded for one item: "result|evidence".
function Get-TaskItem { param([string]$Id, [string]$Issue = '')
    $state = $null
    $binding = if ($Issue) { New-ItlTaskBinding -Issue $Issue } else { $state = Read-DevBranchState -Name 'задача'; Get-ItlTaskBinding $state }
    $record = Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $binding -State $state)
    $item = @(Get-ItlTaskItems -Rules (Get-ItlTaskCompletionRules) -Record $record -Binding $binding | Where-Object { $_.id -ceq $Id })[0]
    return "$($item.result)|$($item.evidence)"
}
function Get-Approval { param([string]$Name)
    $state = Read-DevBranchState -Name 'задача'
    $approval = (Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding (Get-ItlTaskBinding $state) -State $state))['approvals'][$Name]
    return "$($approval['mode'])/$($approval['source'])"
}
function Complete-Item { param([string]$Item, [string]$Result = 'done', [string]$Text = 'доказательство') Invoke-TaskStep 'record' @{ TaskItem = $Item; TaskResult = $Result; TaskText = $Text } }
