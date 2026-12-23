param([ValidateSet('merge', 'dumpresult', 'main', 'applicable')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$old = Join-Path $Root 'исходное.cfe'; $new = Join-Path $Root 'контроль.cfe'
switch ($Part) {
    'merge' {
        # stand-ext3: the never bound branch infobase holds контроль.cfe; merge the original into it.
        Compare1C 'm-before' $BaseW ((Side First ext) + (Side Second file $old))
        Op 'm-merge' $BaseW @('/MergeCfg', $old, '-Extension', $Ext, '-force')
        Compare1C 'm-after-old' $BaseW ((Side First ext) + (Side Second file $old))
        Compare1C 'm-after-new' $BaseW ((Side First ext) + (Side Second file $new))
    }
    'dumpresult' {
        # stand-ext4: Б has the inapplicable version, А the applicable one.
        foreach ($b in $BaseB, $BaseA) {
            $r = Join-Path $Root 'dumpresult.txt'; if (Test-Path -LiteralPath $r) { Remove-Item -LiteralPath $r }
            Op "check-result-$(Split-Path -Leaf $b)" $b @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext, '/DumpResult', $r)
            "    DumpResult=$([IO.File]::ReadAllText($r).Trim([char]0xFEFF, ' ', "`r", "`n"))" | Out-Host
        }
    }
    'main' {
        Compare1C 'm-main-db' $BaseW @('-FirstConfigurationType', 'MainConfiguration', '-SecondConfigurationType', 'DBConfiguration'); $script:LastReport
    }
    'applicable' {
        # stand-ext5: Б holds version 1, which suits both configurations. Then the package parser reads both kinds of log.
        Op 'b-check-ok' $BaseB @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext)
        foreach ($t in '', 'ПроверкаПереноса (0.6.5): Не найден метод "ТолькоВА", указанный в аннотации метода "ПРТ_ТолькоВА".') {
            $x = ConvertTo-ItlPlatformStructuralDiagnostics -Text $t
            "    parser: '$t' -> known=$(@($x.knownDiagnostics).Count) compiler=$(@($x.compilerDiagnostics).Count) unresolved=$(@($x.unresolvedDiagnostics).Count)" | Out-Host
        }
    }
}
