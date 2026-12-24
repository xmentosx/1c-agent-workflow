Describe "Non-interactive 1C startup dialogs" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $CorePath = Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.core.ps1"
        $HelperPath = $context.HelperPath
        $VanessaPath = Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.vanessa.ps1"
        $VanessaBuildPath = Join-Path $RepoRoot "scripts\run-vanessa-build-runtime.ps1"
        $McpHostDumpPath = Join-Path $RepoRoot "vibecoding1c-mcp-host\export-1c-config-dump.ps1"
    }

    It "suppresses startup dialogs except in interactive and TestClient launchers" {
        $tokens = $null
        $errors = $null
        $coreAst = [System.Management.Automation.Language.Parser]::ParseFile($CorePath, [ref]$tokens, [ref]$errors)
        @($errors) | Should -HaveCount 0
        $functions = @($coreAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))

        foreach ($name in @("Invoke-DesignerAttempt", "Invoke-Enterprise")) {
            $functionText = [string](($functions | Where-Object Name -eq $name).Extent.Text)
            $functionText | Should -Match ([regex]::Escape('"/DisableStartupMessages"'))
            $functionText | Should -Match ([regex]::Escape('"/DisableStartupDialogs"'))
        }

        $designer = [string](($functions | Where-Object Name -eq "Invoke-DesignerAttempt").Extent.Text)
        $designer | Should -Match '(?s)\$updateDbIndex -ge 0.*?Get-OneCScheduledJobArguments -InfoBaseKind \$InfoBaseKind -CallerArguments \$DesignerArgs'

        $backgroundEnterprise = [string](($functions | Where-Object Name -eq "Start-EnterpriseBackground").Extent.Text)
        $backgroundEnterprise | Should -Match '(?s)if \(-not \$UseTestClient\)\s*\{\s*\$args \+= "/DisableStartupDialogs"\s*\}'

        $interactiveDesigner = [string](($functions | Where-Object Name -eq "Invoke-DesignerInteractive").Extent.Text)
        $interactiveDesigner | Should -Not -Match ([regex]::Escape('"/DisableStartupDialogs"'))
    }

    It "keeps scheduled jobs off in every client ITL starts for a file infobase" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            [pscustomobject]@{
                file = @(Get-OneCScheduledJobArguments -InfoBaseKind file)
                server = @(Get-OneCScheduledJobArguments -InfoBaseKind server)
                caller = @(Get-OneCScheduledJobArguments -InfoBaseKind file -CallerArguments @('/AllowExecuteScheduledJobs', '-On'))
                testClient = New-VanessaTestClientAdditionalParams -InfoBaseKind file -User 'Иванов Иван' -Password ''
                serverClient = New-VanessaTestClientAdditionalParams -InfoBaseKind server -User '' -Password ''
            }
        }

        ($result.file -join ' ') | Should -Be '/AllowExecuteScheduledJobs -Off'
        $result.server | Should -HaveCount 0
        $result.caller | Should -HaveCount 0
        ([regex]::Matches($result.testClient, '/AllowExecuteScheduledJobs -Off')).Count | Should -Be 1
        $result.serverClient | Should -Not -Match 'AllowExecuteScheduledJobs'
    }

    It "keeps scheduled jobs off in a remote Enterprise launch of a file infobase only" {
        $root = Join-Path $TestDrive 'удалённый запуск'
        $scriptPath = Join-Path $root 'itl-remote-runner\scripts\Invoke-OneCProcess.ps1'
        $lib = Join-Path $root '1c-workflow\scripts\lib'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $scriptPath), $lib | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot '.agents\skills\itl-remote-runner\scripts\Invoke-OneCProcess.ps1') -Destination $scriptPath
        $utf8Bom = [Text.UTF8Encoding]::new($true)
        foreach ($name in @('core', 'runtime-values', 'ports', 'sessions')) {
            $text = ". '" + (Join-Path (Split-Path -Parent $CorePath) "agent-1c.$name.ps1") + "'"
            if ($name -eq 'sessions') {
                $text += "`nfunction Get-OneCSessionWaitParameters { param(`$ContextPath) return @{} }" +
                    "`nfunction Start-OneCProcessBackground { param(`$FilePath, [string[]]`$Arguments, `$InfoBaseKind, `$InfoBasePath, `$Purpose)" +
                    "`n    [IO.File]::WriteAllLines((Join-Path (Split-Path -Parent `$env:ITL_RUN_CONTEXT) 'arguments.txt'), `$Arguments)" +
                    "`n    return [pscustomobject]@{ Id = 1; StartTime = [DateTime]::Now } }"
            }
            [IO.File]::WriteAllText((Join-Path $lib "agent-1c.$name.ps1"), $text, $utf8Bom)
        }
        $platform = 'C:\Program Files\1cv8\bin\1cv8c.exe'
        $previousContext = $env:ITL_RUN_CONTEXT
        try {
            $env:ITL_RUN_CONTEXT = Join-Path $root 'context.json'
            $captured = @{}
            foreach ($case in @('file|ENTERPRISE', 'server|ENTERPRISE', 'file|DESIGNER')) {
                $kind, $mode = $case.Split('|')
                [IO.File]::WriteAllText($env:ITL_RUN_CONTEXT, (@{ jobId = 'job'; operations = @('update'); target = @{
                    workspace = $root; platform = $platform; infoBase = @{ kind = $kind; path = 'C:\База с пробелом' } } } | ConvertTo-Json -Depth 5), $utf8Bom)
                $specPath = Join-Path $root 'spec.json'
                [IO.File]::WriteAllText($specPath, (@{ executable = $platform; mode = $mode; arguments = @('/C', 'probe') } | ConvertTo-Json), $utf8Bom)
                $run = Invoke-TestPowerShellFile -FilePath $scriptPath -Arguments @('-SpecPath', $specPath)
                $run.exitCode | Should -Be 0 -Because ((@($run.stdout) + @($run.stderr)) -join [Environment]::NewLine)
                $captured[$case] = [IO.File]::ReadAllLines((Join-Path $root 'arguments.txt')) -join ' '
            }
        } finally { $env:ITL_RUN_CONTEXT = $previousContext }

        $captured['file|ENTERPRISE'] | Should -BeLike 'ENTERPRISE /F *База с пробелом /AllowExecuteScheduledJobs -Off /C probe'
        $captured['server|ENTERPRISE'] | Should -Not -Match 'AllowExecuteScheduledJobs'
        $captured['file|DESIGNER'] | Should -Not -Match 'AllowExecuteScheduledJobs'
    }

    It "does not prohibit license warning dialogs in Vanessa-created TestClients" {
        $tokens = $null
        $errors = $null
        $vanessaAst = [System.Management.Automation.Language.Parser]::ParseFile($VanessaPath, [ref]$tokens, [ref]$errors)
        @($errors) | Should -HaveCount 0
        $functions = @($vanessaAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
        $additionalParams = [string](($functions | Where-Object Name -eq "New-VanessaTestClientAdditionalParams").Extent.Text)

        $additionalParams | Should -Match ([regex]::Escape('"/DisableStartupMessages"'))
        $additionalParams | Should -Not -Match ([regex]::Escape('"/DisableStartupDialogs"'))
    }

    It "suppresses dialogs in direct qualification and standalone dump launches" {
        $buildText = Get-Content -LiteralPath $VanessaBuildPath -Raw -Encoding UTF8
        $dumpText = Get-Content -LiteralPath $McpHostDumpPath -Raw -Encoding UTF8

        $buildText | Should -Match "(?s)\`$createBaseArguments\s*=\s*@\(.*?'/DisableStartupDialogs'.*?'/Out'"
        $dumpText | Should -Match ([regex]::Escape('"/DisableStartupMessages", "/DisableStartupDialogs", "/Out"'))
    }
}
