# Defense.psm1 -- Defense team builder and roster allocation

function Get-DefenseSuggestions {
    param(
        [array]$Roster,          # Full available roster (CSV objects)
        [hashtable]$TraitIndex,  # CsvName -> @(traits)
        [array]$RoomRulesList,   # All 6 room rule objects
        [array]$OffenseLocked    # Characters you MUST keep for offense
    )

    Write-Host ""
    Write-Host "Defense Builder -- Coming Soon" -ForegroundColor Cyan
    Write-Host "  Use: .\msf.ps1 defense --roster my-roster.json" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  Defense allocates 5 characters per room (30 total)." -ForegroundColor White
    Write-Host "  Characters placed on defense are removed from your offense pool." -ForegroundColor White
    Write-Host "  Priority: tanks, speed disruptors, revivers, speed bar drainers." -ForegroundColor White
}

Export-ModuleMember -Function Get-DefenseSuggestions
