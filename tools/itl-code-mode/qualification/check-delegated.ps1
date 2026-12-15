#Requires -Version 7.5
[CmdletBinding()]
param([Parameter(Mandatory)][string]$CompatibilityRoot)

# Only inspect the retained, isolated output of test-ai-rules-compatibility.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '.agents/skills/1c-workflow/scripts/lib/agent-1c.client-adapters.ps1')
$pin=(Get-Content (Join-Path $PSScriptRoot '../candidate-lock.json') -Raw | ConvertFrom-Json).dependencies.aiRules1c
$fork=Join-Path $CompatibilityRoot 'ai_rules_1c'
if ((git -C $fork rev-parse --verify HEAD) -cne $pin.commit) { throw 'Expected the pinned Code Mode fork in the compatibility stand.' }
$audit=& (Join-Path $PSScriptRoot '../audit-baseline.ps1') -Fork $fork -Candidate $pin.commit | ConvertFrom-Json
# A count alone cannot show whether a particular required skill was dropped.
$skills=@(Get-ChildItem (Join-Path $fork 'content/skills') -Directory | ForEach-Object {
    $path=Join-Path $_.FullName 'SKILL.md'
    if ((Test-Path -LiteralPath $path) -and (Select-String -LiteralPath $path -Pattern '^allowed-tools:.*mcp__' -Quiet)) {
        "content/skills/$($_.Name)"
    }
})
if (!$skills.Count -or $skills.Count -ne $audit.skills) { throw 'Review the complete skill inventory against the committed fork.' }
$clients=Get-ItlClientAdapterRegistry
$inventory=Get-Content (Join-Path $CompatibilityRoot 'delegation/codex.json') -Raw | ConvertFrom-Json
$profiles=(Get-Content (Join-Path $PSScriptRoot '../candidate-lock.json') -Raw | ConvertFrom-Json -AsHashtable).dependencies.itlCodeMode.codexRoleHashes
$roles=@($inventory.roles)
if ($inventory.commit -cne $pin.commit -or !$roles.Count -or (Compare-Object @($profiles.Keys) @($roles.name) -CaseSensitive)) {
    throw 'Reconcile all Codex project map profiles with the pinned fork role inventory.'
}
$reviewer=@($roles|Where-Object name -CEQ '1c-code-reviewer')
if ($reviewer.Count -ne 1 -or (Compare-Object @('Glob','Grep','Read') @($reviewer[0].tools) -CaseSensitive)) {
    throw 'Sharing the project map must preserve file-only review.'
}
foreach ($role in $roles) {
    $file=Join-Path $CompatibilityRoot ('project-codex/.codex/agents/'+$role.name.Substring(3)+'.toml')
    if ($profiles[$role.name] -cne $role.hash -or $role.hash -ine (Get-FileHash $file).Hash) { throw "Changed Codex role $($role.name)." }
}
foreach ($name in $clients.Keys) {
    $project=Join-Path $CompatibilityRoot "project-$name"
    $manifest=Get-Content (Join-Path $project '.ai-rules.json') -Raw | ConvertFrom-Json -AsHashtable
    if ($manifest.version -cnotmatch '^[0-9a-f]{7,40}$' -or !$pin.commit.StartsWith($manifest.version)) { throw "Different fork in $name." }
    $found=@()
    $routing=@()
    foreach ($path in $manifest.files.Keys) {
        $entry=$manifest.files[$path]
        $skill=$path -clike '*/SKILL.md' -and $entry.source -cin $skills
        $rule=$entry.source -cin @('content/rules/subagent-core.md','content/rules/itl-code-mode.md')
        if (!$skill -and !$rule) { continue }
        $file=Join-Path $project $path
        if ((Get-FileHash -LiteralPath $file).Hash -ine $entry.installedHash) { throw "Changed $name/$path." }
        $body=Get-Content -LiteralPath $file -Raw
        if ($skill) {
            $lines=@($body -split '\r?\n' | Where-Object { $_ -cmatch '^allowed-tools:' })
            $expected='allowed-tools: mcp__itl__search, mcp__itl__execute'
            if ($entry.source -cin 'content/skills/1c-live-ib','content/skills/1c-templates-memory') {
                $expected+=', mcp__itl__execute_write'
            }
            if ($lines.Count -ne 1 -or $lines[0] -cne $expected) { throw "Review delegated tools in $name/$path." }
            $found+=$entry.source
        } else {
            if ($entry.source -like '*/subagent-core.md' -and
                ($body -cnotmatch 'itl-code-mode' -or $body -cnotmatch 'shared `execute` for reads only')) {
                throw "Missing role routing in $name/$path."
            }
            if ($entry.source -like '*/itl-code-mode.md' -and
                ($body -cnotmatch 'Delegation grants no additional access' -or
                 $body -cnotmatch 'Never request a write or approval from a read-only role' -or
                 $body -cnotmatch 'A file-only reviewer must not call MCP')) {
                throw "Missing managed delegation limits in $name/$path."
            }
            $routing+=$entry.source
        }
    }
    if ($name -eq 'claude-code') {
        $role=Get-Content (Join-Path $project '.claude/agents/explorer.md') -Raw
        if ($role -cnotmatch '(?m)^disallowedTools:.*\bmcp__itl__execute_write\b' -or
            $role -cmatch '(?m)^disallowedTools:.*\bmcp__itl__execute\b') { throw 'Check the Claude explorer read and write boundary.' }
    }
    if ((Compare-Object $skills $found -CaseSensitive) -or
        (Compare-Object @('content/rules/subagent-core.md','content/rules/itl-code-mode.md') $routing -CaseSensitive)) {
        throw "Missing or duplicate delegated files for $name. Reconcile the fork and repeat client compatibility."
    }
}
[ordered]@{fork=$pin.commit;clients=$clients.Count;skillsPerClient=$skills.Count;logicalNames=$audit.symbols;scope='installed files only'} | ConvertTo-Json
