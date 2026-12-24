param([ValidateSet('dump', 'colleague', 'branch', 'copies')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$cfe = Join-Path $Root 'исходное.cfe'
switch ($Part) {
    'dump' {
        Op 'dump-cfe' $BaseA @('/DumpCfg', $cfe, '-Extension', $Ext)
        Op 'dump-files' $BaseA @('/DumpConfigToFiles', $Branch, '-Extension', $Ext, '-Format', 'Hierarchical')
    }
    'colleague' {
        Op 'c-loadcfg-cfe' $BaseC @('/LoadCfg', $cfe, '-Extension', $Ext)
        Op 'bind-c' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryBindCfg', '-Extension', $Ext, '-forceBindAlreadyBindedUser', '-forceReplaceCfg'))
        Op 'bind-c-updatedb' $BaseC @('/UpdateDBCfg', '-Extension', $Ext)
    }
    'branch' {
        New-Base $BaseW
        Op 'w-load' $BaseW @('/LoadConfigFromFiles', $SrcA, '/UpdateDBCfg')
        Op 'w-ext' $BaseW @('/LoadCfg', $cfe, '-Extension', $Ext)
        Op 'w-updatedb' $BaseW @('/UpdateDBCfg', '-Extension', $Ext)
    }
    'copies' {
        $standDir = Split-Path -Parent $Root; $tmp = Split-Path -Parent $standDir
        foreach ($n in 2..5) { Copy-Item -LiteralPath $standDir -Destination (Join-Path $tmp "stand-ext$n") -Recurse; "copied stand-ext$n" }
        "size MB: $([math]::Round((Get-ChildItem -LiteralPath $standDir -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))"
    }
}
