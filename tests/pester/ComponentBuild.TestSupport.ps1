# A console tool with no dependencies stands in for npm, python and friends.
function New-ComponentToolExecutable {
    param([Parameter(Mandatory)][string]$Path)

    Add-Type -OutputAssembly $Path -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;
public static class ComponentTool {
    public static int Main(string[] args) {
        Console.OutputEncoding = new UTF8Encoding(false);
        string verb = args.Length > 0 ? args[0] : "";
        if (verb == "echo") {
            StringBuilder text = new StringBuilder();
            for (int i = 1; i < args.Length; i++) text.Append(args[i]).Append('\n');
            File.WriteAllText("arguments.txt", text.ToString(), new UTF8Encoding(false));
            Console.WriteLine("получено: " + (args.Length - 1));
            return 0;
        }
        if (verb == "copy") {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(args[2])));
            File.Copy(args[1], args[2], true);
            return 0;
        }
        if (verb == "expect") {
            bool found = File.ReadAllText(args[1]).Contains(args[2]);
            Console.WriteLine(found ? "проверка пройдена" : "проверка не пройдена");
            return found ? 0 : 1;
        }
        if (verb == "append") { File.AppendAllText(args[1], args[2]); return 0; }
        if (verb == "hang") {
            ProcessStartInfo info = new ProcessStartInfo(Process.GetCurrentProcess().MainModule.FileName, "sleep");
            info.UseShellExecute = false;
            Process child = Process.Start(info);
            File.WriteAllText(args[1], Process.GetCurrentProcess().Id + " " + child.Id);
            Console.WriteLine("жду ответа");
            Thread.Sleep(120000);
            return 0;
        }
        if (verb == "sleep") { Thread.Sleep(120000); return 0; }
        Console.Error.WriteLine("ошибка сборки");
        return 3;
    }
}
'@
}

function New-ComponentTestProject {
    param([Parameter(Mandatory)][object[]]$Components, [switch]$NoGit, [hashtable]$Files = @{}, [hashtable]$Settings = @{})

    $root = Join-Path ([IO.Path]::GetTempPath()) ('itl сборка модуль ' + [guid]::NewGuid().ToString('N'))
    $config = [ordered]@{ schemaVersion = 1; projectKind = 'standalone'; components = $Components }
    foreach ($name in $Settings.Keys) { $config[$name] = $Settings[$name] }
    Write-ComponentTestFile -Path (Join-Path $root '.agent-1c\project.json') -Value ($config | ConvertTo-Json -Depth 20)
    Write-ComponentTestFile -Path (Join-Path $root '.gitignore') -Value "/logs/`n/build/`n/.agent-1c/runtime/`nnode_modules/`ndist/`n"
    foreach ($name in $Files.Keys) { Write-ComponentTestFile -Path (Join-Path $root $name) -Value $Files[$name] }
    if (-not $NoGit) {
        & git -C $root init --quiet
        & git -C $root config user.email test@example.com
        & git -C $root config user.name Fixture
        & git -C $root config core.autocrlf false
        Save-ComponentTestCommit -Root $root
    }
    return $root
}

function Save-ComponentTestCommit {
    param([Parameter(Mandatory)][string]$Root)
    foreach ($arguments in @(@('add', '--all'), @('commit', '--quiet', '--allow-empty', '-m', 'fixture'))) {
        $output = & git -C $Root @arguments 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($arguments -join ' ') failed: $output" }
    }
}

function Write-ComponentTestFile {
    param([Parameter(Mandatory)][string]$Path, [string]$Value)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    [IO.File]::WriteAllText($Path, $Value, [Text.UTF8Encoding]::new($false))
}

function Set-ComponentTestProject {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][scriptblock]$Change)
    $path = Join-Path $Root '.agent-1c\project.json'
    $config = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    & $Change $config
    Write-ComponentTestFile -Path $path -Value ($config | ConvertTo-Json -Depth 20)
}

function Invoke-ComponentTestAction {
    param([Parameter(Mandatory)][string]$HelperPath, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Action, [string[]]$Arguments = @())
    $statusPath = Join-Path $Root '.agent-1c\runtime\test-status.json'
    $result = Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments (@('-ProjectRoot', $Root, '-Action', $Action, '-RunStatusPath', $statusPath) + $Arguments)
    $status = $(if (Test-Path -LiteralPath $statusPath) { [IO.File]::ReadAllText($statusPath) | ConvertFrom-Json })
    [pscustomobject]@{ exitCode = $result.exitCode; text = $result.combinedText; status = $status }
}
