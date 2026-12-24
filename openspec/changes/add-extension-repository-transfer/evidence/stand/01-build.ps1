. (Join-Path $PSScriptRoot 'stand-lib.ps1')
if (Test-Path -LiteralPath $BaseA) { throw 'stand exists' }
$fixture = Join-Path $repoRoot 'tests\fixtures\gate-stand\cf'
$longCatalog = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'
$catalogTemplate = [IO.File]::ReadAllText((Join-Path $fixture "Catalogs\$longCatalog.xml"))
function New-Uuids([string]$Text) { [regex]::Replace($Text, '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', { [guid]::NewGuid().ToString() }) }
# Two different configurations: А has a method that Б lacks.
foreach ($side in @(@{ dir = $SrcA; name = 'КонфигурацияА' }, @{ dir = $SrcB; name = 'КонфигурацияБ' })) {
    New-Item -ItemType Directory -Force -Path $side.dir | Out-Null
    foreach ($d in 'Languages', 'Roles', 'CommonModules') { Copy-Item -LiteralPath (Join-Path $fixture $d) -Destination $side.dir -Recurse }
    $c = [IO.File]::ReadAllText((Join-Path $fixture 'Configuration.xml'))
    $c = $c.Replace("`t`t`t<CommonTemplate>ITLДвоичныйМакетПроверки</CommonTemplate>`r`n", '').Replace("`t`t`t<Catalog>$longCatalog</Catalog>`r`n", '').Replace("`t`t`t<DataProcessor>ITLОбработкаПроверкиОбработчиковФормы</DataProcessor>`r`n", '')
    $c = $c.Replace('ITLМинимальнаяКонфигурацияСтендаГейтов', $side.name)
    if ($side.dir -eq $SrcB) {
        $c = New-Uuids $c.Replace('9cd510cd-abfc-11d4-9434-004095e12fc7', '@1@').Replace('9fcd25a0-4822-11d4-9414-008048da11f9', '@2@').Replace('e3687481-0a87-462c-a166-9f34594f9bba', '@3@').Replace('9de14907-ec23-4a07-96f0-85521cb6b53b', '@4@').Replace('51f2d5d8-ea4d-4064-8892-82951750031e', '@5@').Replace('e68182ea-4237-4383-967f-90c1e3370bc7', '@6@').Replace('fb282519-d103-4dd3-bc12-cb271d631dfc', '@7@')
        $c = $c.Replace('@1@', '9cd510cd-abfc-11d4-9434-004095e12fc7').Replace('@2@', '9fcd25a0-4822-11d4-9414-008048da11f9').Replace('@3@', 'e3687481-0a87-462c-a166-9f34594f9bba').Replace('@4@', '9de14907-ec23-4a07-96f0-85521cb6b53b').Replace('@5@', '51f2d5d8-ea4d-4064-8892-82951750031e').Replace('@6@', 'e68182ea-4237-4383-967f-90c1e3370bc7').Replace('@7@', 'fb282519-d103-4dd3-bc12-cb271d631dfc')
    }
    [IO.File]::WriteAllText((Join-Path $side.dir 'Configuration.xml'), $c, $bom)
}
$m = Module $SrcA 'ITLСерверныйОбщийМодуль'
Put $m ([IO.File]::ReadAllText($m).TrimEnd() + "`r`n`r`nФункция ТолькоВА() Экспорт`r`n`r`n`tВозврат 1;`r`n`r`nКонецФункции`r`n")

# Extension: adopted language and module, own module, own catalog.
$head = [regex]::Match([IO.File]::ReadAllText((Join-Path $repoRoot 'tests\fixtures\client-mcp-language\Configuration.xml')), '(?s)^.*?</Properties>').Value
$head = $head -replace '(?s)\s*<xr:PropertyState>.*?</xr:PropertyState>', ''
$head = $head.Replace('client_mcp', $Ext).Replace('Client mcp', 'Проверка переноса').Replace('Мсп_', 'ПРТ_').Replace('Version8_3_20', 'Version8_3_27')
$head = $head.Replace('<ScriptVariant>', "<DefaultLanguage>Language.Русский</DefaultLanguage>`r`n`t`t`t<ScriptVariant>")
$cfgXml = $head + "`r`n`t`t<ChildObjects>`r`n`t`t`t<Language>Русский</Language>`r`n`t`t`t<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n`t`t`t<CommonModule>ПРТ_Сервер</CommonModule>`r`n`t`t`t<CommonModule>ПРТ_Коллега</CommonModule>`r`n`t`t`t<Catalog>ПРТ_Журнал</Catalog>`r`n`t`t</ChildObjects>`r`n`t</Configuration>`r`n</MetaDataObject>`r`n"
Put (Join-Path $SrcE 'Configuration.xml') $cfgXml
$open = [regex]::Match($cfgXml, '(?s)^.*?<MetaDataObject[^>]*>').Value
Put (Join-Path $SrcE 'Languages\Русский.xml') ($open + "`r`n`t<Language uuid=`"$([guid]::NewGuid())`">`r`n`t`t<InternalInfo/>`r`n`t`t<Properties>`r`n`t`t`t<ObjectBelonging>Adopted</ObjectBelonging>`r`n`t`t`t<Name>Русский</Name>`r`n`t`t`t<Comment/>`r`n`t`t`t<ExtendedConfigurationObject>f40d1144-ab2b-4477-80a0-9e8ef0d61b90</ExtendedConfigurationObject>`r`n`t`t`t<LanguageCode>ru</LanguageCode>`r`n`t`t</Properties>`r`n`t</Language>`r`n</MetaDataObject>`r`n")
$cm = [IO.File]::ReadAllText((Join-Path $fixture 'CommonModules\ITLСерверныйОбщийМодуль.xml'))
Put (Join-Path $SrcE 'CommonModules\ITLСерверныйОбщийМодуль.xml') ($open + "`r`n`t<CommonModule uuid=`"$([guid]::NewGuid())`">`r`n`t`t<InternalInfo>`r`n`t`t`t<xr:PropertyState>`r`n`t`t`t`t<xr:Property>Module</xr:Property>`r`n`t`t`t`t<xr:State>Extended</xr:State>`r`n`t`t`t</xr:PropertyState>`r`n`t`t</InternalInfo>`r`n`t`t<Properties>`r`n`t`t`t<ObjectBelonging>Adopted</ObjectBelonging>`r`n`t`t`t<Name>ITLСерверныйОбщийМодуль</Name>`r`n`t`t`t<Comment/>`r`n`t`t`t<ExtendedConfigurationObject>9fc77a3f-4814-413b-a43e-f50ad855a6a2</ExtendedConfigurationObject>`r`n`t`t`t<Global>false</Global>`r`n`t`t`t<ClientManagedApplication>false</ClientManagedApplication>`r`n`t`t`t<Server>true</Server>`r`n`t`t`t<ExternalConnection>false</ExternalConnection>`r`n`t`t`t<ClientOrdinaryApplication>false</ClientOrdinaryApplication>`r`n`t`t`t<ServerCall>true</ServerCall>`r`n`t`t</Properties>`r`n`t</CommonModule>`r`n</MetaDataObject>`r`n")
Put (Module $SrcE 'ITLСерверныйОбщийМодуль') "&Вместо(`"ПроверочноеЗначение`")`r`nФункция ПРТ_ПроверочноеЗначение() Экспорт`r`n`r`n`tВозврат ПродолжитьВызов();`r`n`r`nКонецФункции`r`n"
foreach ($n in 'ПРТ_Сервер', 'ПРТ_Коллега') {
    Put (Join-Path $SrcE "CommonModules\$n.xml") (New-Uuids $cm.Replace('ITLСерверныйОбщийМодуль', $n).Replace('ITL серверный общий модуль', $n))
    Put (Module $SrcE $n) "Функция Значение() Экспорт`r`n`r`n`tВозврат `"исходно`";`r`n`r`nКонецФункции`r`n"
}
Put (Join-Path $SrcE 'Catalogs\ПРТ_Журнал.xml') (New-Uuids $catalogTemplate.Replace($longCatalog, 'ПРТ_Журнал').Replace('ITL справочник с длинным кириллическим именем', 'Журнал переноса'))

foreach ($b in $BaseA, $BaseB, $BaseC) { New-Base $b }
Op 'load-a' $BaseA @('/LoadConfigFromFiles', $SrcA, '/UpdateDBCfg')
Op 'load-c' $BaseC @('/LoadConfigFromFiles', $SrcA, '/UpdateDBCfg')
Op 'load-b' $BaseB @('/LoadConfigFromFiles', $SrcB, '/UpdateDBCfg')
Op 'load-ext-a' $BaseA @('/LoadConfigFromFiles', $SrcE, '-Extension', $Ext, '-Format', 'Hierarchical')
Op 'updatedb-ext-a' $BaseA @('/UpdateDBCfg', '-Extension', $Ext)
