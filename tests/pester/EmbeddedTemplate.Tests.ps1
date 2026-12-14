Describe 'Explicit binary template comparison' {
    BeforeAll {
        $check = Join-Path $PSScriptRoot '../../.agents/skills/1c-workflow/scripts/test-embedded-template.ps1'
    }
    BeforeEach {
        $dir = Join-Path $TestDrive ('Тест макета ' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($dir)
        $paths = @{
            AssetPath = Join-Path $dir 'Сборка [a].html'
            TemplatePath = Join-Path $dir 'Макет [a].bin'
            ReadBackPath = Join-Path $dir 'Из базы.bin'
        }
        $data = [byte[]]@(239,187,191,0,10,13,10,254,255)
        foreach ($file in $paths.Values) { [IO.File]::WriteAllBytes($file,$data) }
        $paths.BuildSha256 = (Get-FileHash -LiteralPath $paths.AssetPath -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    It 'reports only the inputs actually compared and releases the files' {
        $three = & $check @paths
        $three.compared | Should -Be @('asset','template','readback')
        $three.bytes | Should -Be $data.Length
        $three.sha256 | Should -BeExactly $paths.BuildSha256
        $paths.Remove('ReadBackPath')
        $two = & $check @paths
        $two.compared | Should -Be @('asset','template')
        $two.byteMatch | Should -BeTrue
        $stream = [IO.File]::Open($paths.AssetPath,'Open','ReadWrite','None')
        $stream.Dispose()
    }
    It 'detects stale or manually edited <Role> and never replaces its bytes' -ForEach @(
        @{Field='AssetPath';Role='asset'}
        @{Field='TemplatePath';Role='template'}
        @{Field='ReadBackPath';Role='readback'}
    ) {
        [IO.File]::WriteAllBytes($paths[$Field],[byte[]]@(239,187,191,0,10,10,254,255))
        $before = (Get-FileHash -LiteralPath $paths[$Field]).Hash
        { & $check @paths } | Should -Throw "*EMBEDDED_BYTES_CHANGED: $Role *"
        (Get-FileHash -LiteralPath $paths[$Field]).Hash | Should -BeExactly $before
        [IO.File]::WriteAllBytes($paths[$Field],$data)
        (& $check @paths).byteMatch | Should -BeTrue
    }
    It 'suggests checking EDT checkout line endings while rejecting even a CRLF-only difference' {
        $paths.Remove('ReadBackPath')
        $paths.TemplatePath = Join-Path $dir 'Template.txt'
        [IO.File]::WriteAllText($paths.AssetPath,"План`n")
        [IO.File]::WriteAllText($paths.TemplatePath,"План`r`n")
        $paths.BuildSha256 = (Get-FileHash -LiteralPath $paths.AssetPath).Hash
        { & $check @paths } | Should -Throw '*EMBEDDED_BYTES_CHANGED: template *manual edits*CRLF/LF*'
        [IO.File]::ReadAllText($paths.TemplatePath) | Should -BeExactly "План`r`n"
        [IO.File]::Copy($paths.AssetPath,$paths.TemplatePath,$true)
        (& $check @paths).byteMatch | Should -BeTrue
    }
    It 'does not accept an absent requested file, a repeated path, or two identical stale files' {
        $paths.ReadBackPath = Join-Path $dir 'Нет файла'
        { & $check @paths } | Should -Throw '*EMBEDDED_INPUT_MISSING*readback*'
        $paths.ReadBackPath = $paths.TemplatePath
        { & $check @paths } | Should -Throw '*EMBEDDED_INPUT_INVALID*'
        $paths.Remove('ReadBackPath')
        foreach ($file in @($paths.AssetPath,$paths.TemplatePath)) { [IO.File]::WriteAllText($file,'stale') }
        { & $check @paths } | Should -Throw '*EMBEDDED_BYTES_CHANGED: asset*'
    }
}
