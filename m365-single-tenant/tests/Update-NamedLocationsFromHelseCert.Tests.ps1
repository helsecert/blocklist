$ErrorActionPreference = 'Stop'
$testDir = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $testDir | Out-Null

try {
    $source = Join-Path $PSScriptRoot '../Update-NamedLocationsFromHelseCert.ps1'
    $testScript = Join-Path $testDir 'Update-NamedLocationsFromHelseCert.ps1'
    $config = Join-Path $testDir 'config.txt'
    $download = Join-Path $testDir 'blocklist.txt'
    $scriptText = Get-Content -Raw $source
    $scriptText = $scriptText.Replace('#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Identity.SignIns', '')
    $scriptText = $scriptText.Replace('$configfil = "C:\Scripts\_Task scheduler\config.txt"', "`$configfil = '$config'")
    Set-Content -Path $testScript -Value $scriptText
    @(
        '$TenantId = tenant'
        '$AppId = app'
        '$CertificateThumbprint = thumbprint'
        '$NBPpass = key'
        '$smtpserver = smtp'
        '$smtpto = recipient@example.com'
        '$smtpfrom = sender@example.com'
        "`$NamedLocations = $download"
        '$blocklistdomain = example.com'
    ) | Set-Content $config

    $global:HelseCertTestState = @{}
    function Import-Module { param($Name) }
    function Connect-MgGraph { param($TenantId, $AppId, $CertificateThumbprint) }
    function Disconnect-MgGraph {}
    function Write-Host { param($Object, $ForegroundColor) }
    function Write-Warning { param($Message) $global:HelseCertTestState.warnings.Add($Message) }
    function Invoke-WebRequest { param($Uri) [pscustomobject]@{ Content = $global:HelseCertTestState.content } }
    function Send-MailMessage { param($SmtpServer, $To, $From, $Subject, $Body, $Encoding) $global:HelseCertTestState.mailSent = $true }
    function Get-MgIdentityConditionalAccessNamedLocation {
        param([switch]$All)
        if ($global:HelseCertTestState.failEnumeration) { throw 'Graph enumeration failed' }
        $global:HelseCertTestState.existing
    }
    function New-MgIdentityConditionalAccessNamedLocation {
        param($BodyParameter)
        if ($BodyParameter.DisplayName -eq $global:HelseCertTestState.failName) { throw 'Graph create failed' }
        $location = [pscustomobject]@{ Id = "id-$($BodyParameter.DisplayName)"; DisplayName = $BodyParameter.DisplayName }
        $global:HelseCertTestState.existing.Add($location)
        $global:HelseCertTestState.writes.Add([pscustomobject]@{ Operation = 'create'; Id = $location.Id; Body = $BodyParameter })
        $location
    }
    function Update-MgIdentityConditionalAccessNamedLocation {
        param($NamedLocationId, $BodyParameter)
        if ($BodyParameter.DisplayName -eq $global:HelseCertTestState.failName) { throw 'Graph update failed' }
        $global:HelseCertTestState.writes.Add([pscustomobject]@{ Operation = 'update'; Id = $NamedLocationId; Body = $BodyParameter })
    }
    function Assert-True($condition, $message) {
        if (-not $condition) { throw "Assertion failed: $message" }
    }
    function Initialize-TestRun($content, $existing = @()) {
        $global:HelseCertTestState.content = $content
        $global:HelseCertTestState.existing = [System.Collections.Generic.List[object]]::new()
        foreach ($location in $existing) { $global:HelseCertTestState.existing.Add($location) }
        $global:HelseCertTestState.writes = [System.Collections.Generic.List[object]]::new()
        $global:HelseCertTestState.warnings = [System.Collections.Generic.List[string]]::new()
        $global:HelseCertTestState.mailSent = $false
        $global:HelseCertTestState.failName = ''
        $global:HelseCertTestState.failEnumeration = $false
    }

    $cidrs = @(0..22999 | ForEach-Object { "10.$([math]::Floor($_ / 256)).$($_ % 256).0/24" })
    $smallList = ($cidrs[0..1999] + @('2001:db8::/32', $cidrs[0])) -join "`n"
    Initialize-TestRun $smallList
    & $testScript
    $writes = $global:HelseCertTestState.writes
    Assert-True ($writes.Count -eq 10 -and @($writes | Where-Object Operation -eq 'create').Count -eq 10) 'initial run creates ten locations'
    Assert-True ($writes[0].Body.DisplayName -eq 'HelseCERT-Blocklist-01' -and $writes[9].Body.DisplayName -eq 'HelseCERT-Blocklist-10') 'locations are numbered 01 through 10'
    Assert-True ($writes[0].Body.IpRanges.Count -eq 2000 -and $writes[1].Body.IpRanges.Count -eq 1) '2001 unique ranges split at 2000'
    $ranges = @($writes[0].Body.IpRanges) + @($writes[1].Body.IpRanges)
    Assert-True (@($ranges | Where-Object { $_.CidrAddress -eq '2001:db8::/32' -and $_.'@odata.type' -eq '#microsoft.graph.iPv6CidrRange' }).Count -eq 1) 'IPv6 type preserved'
    Assert-True (@($ranges | Select-Object -ExpandProperty CidrAddress -Unique).Count -eq 2001) 'all unique CIDRs written once'
    Assert-True ($writes[9].Body.IpRanges.Count -eq 1 -and $writes[9].Body.IpRanges[0].CidrAddress -eq $ranges[0].CidrAddress) 'unused location contains current CIDR only'
    Assert-True ($global:HelseCertTestState.warnings.Count -eq 10) 'each created location produces a policy warning'

    $existing = @($global:HelseCertTestState.existing)
    Initialize-TestRun $smallList @($existing[0], $existing[2], [pscustomobject]@{ Id = 'unrelated'; DisplayName = 'HelseCERT-Blocklist-other' })
    & $testScript
    Assert-True (@($global:HelseCertTestState.writes | Where-Object Operation -eq 'update').Count -eq 2) 'matching existing locations are updated'
    Assert-True (@($global:HelseCertTestState.writes | Where-Object Operation -eq 'create').Count -eq 8) 'missing locations are created'
    Assert-True ($global:HelseCertTestState.writes[0].Id -eq $existing[0].Id -and $global:HelseCertTestState.writes[2].Id -eq $existing[2].Id) 'mixed run preserves matching IDs'

    Initialize-TestRun '192.0.2.0/24' $existing
    & $testScript
    Assert-True (@($global:HelseCertTestState.writes | Where-Object Operation -eq 'update').Count -eq 10) 'existing locations updated rather than recreated'
    Assert-True ($global:HelseCertTestState.writes[0].Id -eq $existing[0].Id) 'existing location ID preserved'

    Initialize-TestRun ($cidrs[0..19999] -join "`n")
    & $testScript
    Assert-True ($global:HelseCertTestState.writes.Count -eq 10 -and $global:HelseCertTestState.writes[9].Body.IpRanges.Count -eq 2000) '20000 ranges fit in ten locations'

    Initialize-TestRun ($cidrs[0..20000] -join "`n")
    & $testScript
    Assert-True ($global:HelseCertTestState.writes.Count -eq 20 -and $global:HelseCertTestState.writes[10].Body.IpRanges.Count -eq 1) '20001 ranges cause allocation of twenty locations'

    Initialize-TestRun ($cidrs -join "`n")
    & $testScript
    $writes = $global:HelseCertTestState.writes
    Assert-True ($writes.Count -eq 20 -and $writes[19].Body.DisplayName -eq 'HelseCERT-Blocklist-20') '23000 ranges use twenty locations'
    Assert-True ($writes[11].Body.IpRanges.Count -eq 1000) 'last populated location has remaining 1000 ranges'
    $actualCidrs = @($writes[0..11] | ForEach-Object { $_.Body.IpRanges | ForEach-Object { $_.CidrAddress } })
    Assert-True ($actualCidrs.Count -eq 23000 -and @(Compare-Object $cidrs $actualCidrs).Count -eq 0) '23000 ranges are fully represented'
    $existing = @($global:HelseCertTestState.existing)

    Initialize-TestRun '192.0.2.0/24' $existing
    & $testScript
    Assert-True ($global:HelseCertTestState.writes.Count -eq 20 -and $global:HelseCertTestState.writes[19].Body.IpRanges[0].CidrAddress -eq '192.0.2.0/24') 'existing surplus locations are updated after shrink'

    $duplicate = [pscustomobject]@{ Id = 'other-id'; DisplayName = 'helsecert-blocklist-01' }
    Initialize-TestRun '192.0.2.0/24' ($existing + $duplicate)
    try {
        & $testScript
        throw 'Expected duplicate names to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Flere Named Locations heter') 'duplicate names rejected'
        Assert-True ($global:HelseCertTestState.writes.Count -eq 0) 'duplicate names cause no writes'
    }

    $countryLocation = [pscustomobject]@{ Id = 'country'; DisplayName = 'HelseCERT-Blocklist-01'; AdditionalProperties = @{ '@odata.type' = '#microsoft.graph.countryNamedLocation' } }
    Initialize-TestRun '192.0.2.0/24' @($countryLocation)
    try {
        & $testScript
        throw 'Expected country location to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'ikke IP-basert' -and $global:HelseCertTestState.writes.Count -eq 0) 'non-IP locations cause no writes'
    }

    Initialize-TestRun '192.0.2.0/24'
    $global:HelseCertTestState.failEnumeration = $true
    try {
        & $testScript
        throw 'Expected enumeration to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Graph enumeration failed' -and $global:HelseCertTestState.writes.Count -eq 0) 'enumeration failure stops writes'
    }

    Initialize-TestRun ''
    & $testScript
    Assert-True ($global:HelseCertTestState.writes.Count -eq 0 -and $global:HelseCertTestState.mailSent) 'empty download sends mail without writing'

    Initialize-TestRun '192.0.2.0/24' $existing
    $global:HelseCertTestState.failName = 'HelseCERT-Blocklist-02'
    try {
        & $testScript
        throw 'Expected update to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Graph update failed' -and $global:HelseCertTestState.writes.Count -eq 1) 'update failure stops further writes'
    }

    Initialize-TestRun '192.0.2.0/24'
    $global:HelseCertTestState.failName = 'HelseCERT-Blocklist-02'
    try {
        & $testScript
        throw 'Expected create to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Graph create failed' -and $global:HelseCertTestState.writes.Count -eq 1) 'create failure stops further writes'
    }
    Write-Output 'All named location tests passed.'
}
finally {
    Remove-Variable -Name HelseCertTestState -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $testDir -Recurse -Force
}
