$teams = Get-Content 'data\teams.json' -Raw -Encoding UTF8 | ConvertFrom-Json
$names = @('ODIN','HELLVERINE','SATANA','THE HOOD','AZAZEL','BLUE MARVEL','CANNONBALL','WARLOCK','WOLFSBANE','SUNSPOT')
foreach ($name in $names) {
    $c = $teams.characters | Where-Object { $_.name -ieq $name }
    if (-not $c) { $c = @($teams.characters | Where-Object { $_.name -imatch $name })[0] }
    if ($c) {
        $hasMythic    = $c.traits -icontains 'Mythic'
        $hasProtector = $c.traits -icontains 'Protector'
        Write-Host ("{0}: Mythic={1}  Protector={2}  | {3}" -f $c.name, $hasMythic, $hasProtector, ($c.traits -join ', '))
    } else {
        Write-Host ("NOT FOUND: {0}" -f $name)
    }
}
