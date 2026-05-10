# Inserts THANOS (EMPOWERED) into the CSV immediately after THANOS
# using identical stats (only abilities differ between the two forms)

$csvPath = 'data/hero-stat-list-7yellow-starktech1-no-passives-g21-level110.csv'
$lines = [System.IO.File]::ReadAllLines($csvPath, [System.Text.Encoding]::UTF8)

# Check if already patched
$alreadyHas = $false
foreach ($l in $lines) { if ($l -match 'THANOS \(EMPOWERED\)') { $alreadyHas = $true; break } }
if ($alreadyHas) { Write-Host "Already present - skipping." -ForegroundColor Yellow; exit 0 }

$insertAfterIdx = -1
for ($i = 0; $i -lt $lines.Length; $i++) {
    if ($lines[$i] -match '^322,THANOS,') { $insertAfterIdx = $i; break }
}
if ($insertAfterIdx -lt 0) { Write-Host "ERROR: THANOS row not found" -ForegroundColor Red; exit 1 }

$parts = $lines[$insertAfterIdx] -split ','
$parts[1] = 'THANOS (EMPOWERED)'
$empRow = $parts -join ','

$out = [System.Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt $lines.Length; $i++) {
    $out.Add($lines[$i])
    if ($i -eq $insertAfterIdx) { $out.Add($empRow) }
}

[System.IO.File]::WriteAllLines($csvPath, $out.ToArray(), [System.Text.Encoding]::UTF8)
Write-Host ("Inserted: " + $empRow) -ForegroundColor Green
Write-Host "Done." -ForegroundColor Cyan
