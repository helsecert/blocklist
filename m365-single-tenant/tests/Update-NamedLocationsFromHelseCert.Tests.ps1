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
    $baseConfig = @(
        '$TenantId = 11111111-1111-1111-1111-111111111111'
        '$AppId = 22222222-2222-2222-2222-222222222222'
        '$CertificateThumbprint = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
        '$blocklistAPIkey = key'
        "`$BlocklistFile = $download"
        '$blocklistdomain = example.com'
    )
    $baseConfig | Set-Content $config

    $global:HelseCertTestState = @{}
    function Import-Module { param($Name) }
    function Connect-MgGraph { param($TenantId, $AppId, $CertificateThumbprint) }
    function Disconnect-MgGraph {}
    function Write-Host { param($Object, $ForegroundColor) }
    function Write-Warning { param($Message) $global:HelseCertTestState.warnings.Add($Message) }
    function Start-Sleep { param($Seconds) $global:HelseCertTestState.delays.Add([int]$Seconds) }
    function Invoke-WebRequest {
        param($Uri)
        $global:HelseCertTestState.requestUri = $Uri
        [pscustomobject]@{ Content = $global:HelseCertTestState.content }
    }
    function Get-MgIdentityConditionalAccessNamedLocation {
        param([switch]$All)
        if ($global:HelseCertTestState.failEnumeration) { throw 'Graph enumeration failed' }
        $global:HelseCertTestState.existing
    }
    function Get-MgIdentityConditionalAccessPolicy {
        param([switch]$All)
        if ($global:HelseCertTestState.failPolicyEnumeration) { throw 'Policy enumeration failed' }
        $global:HelseCertTestState.policies
    }
    function New-MgIdentityConditionalAccessNamedLocation {
        param($BodyParameter)
        if ($BodyParameter.DisplayName -eq $global:HelseCertTestState.failName) {
            $global:HelseCertTestState.failedAttempts++
            throw 'Graph create failed Status: 500'
        }
        $location = [pscustomobject]@{ Id = "id-$($BodyParameter.DisplayName)"; DisplayName = $BodyParameter.DisplayName }
        $global:HelseCertTestState.existing.Add($location)
        $global:HelseCertTestState.writes.Add([pscustomobject]@{ Operation = 'create'; Id = $location.Id; Body = $BodyParameter })
        $location
    }
    function Update-MgIdentityConditionalAccessNamedLocation {
        param($NamedLocationId, $BodyParameter)
        if ($BodyParameter.DisplayName -eq $global:HelseCertTestState.retryName) {
            $global:HelseCertTestState.retryAttempts++
            if ($global:HelseCertTestState.retryAttempts -le $global:HelseCertTestState.failuresBeforeSuccess) {
                $exception = [System.Exception]::new("Graph update failed Status: $($global:HelseCertTestState.statusCode)")
                if ($global:HelseCertTestState.structuredStatus) {
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = $global:HelseCertTestState.statusCode })
                }
                throw $exception
            }
        }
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
        $global:HelseCertTestState.failName = ''
        $global:HelseCertTestState.failEnumeration = $false
        $global:HelseCertTestState.failPolicyEnumeration = $false
        $global:HelseCertTestState.policies = @()
        $global:HelseCertTestState.delays = [System.Collections.Generic.List[int]]::new()
        $global:HelseCertTestState.retryName = ''
        $global:HelseCertTestState.retryAttempts = 0
        $global:HelseCertTestState.failedAttempts = 0
        $global:HelseCertTestState.structuredStatus = $false
    }

    $cidrs = @(0..22999 | ForEach-Object { "10.$([math]::Floor($_ / 256)).$($_ % 256).0/24" })
    $shortCidrs = @(1..11 | ForEach-Object { "192.0.2.$_/32" })
    $shortList = $shortCidrs -join "`n"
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
    Assert-True ($global:HelseCertTestState.warnings.Count -eq 10 -and @($global:HelseCertTestState.warnings | Where-Object { $_ -match 'ikke eksplisitt referert' }).Count -eq 10) 'each unreferenced created location produces a policy warning'

    $existing = @($global:HelseCertTestState.existing)
    Initialize-TestRun $shortList $existing
    $global:HelseCertTestState.policies = @(
        [pscustomobject]@{ Conditions = [pscustomobject]@{ Locations = [pscustomobject]@{ IncludeLocations = @($existing[0].Id.ToUpper()); ExcludeLocations = @($existing[1].Id) } } }
        [pscustomobject]@{ Conditions = $null }
        [pscustomobject]@{ Conditions = [pscustomobject]@{ Locations = [pscustomobject]@{ IncludeLocations = @('All'); ExcludeLocations = @() } } }
    )
    & $testScript
    $policyWarnings = @($global:HelseCertTestState.warnings | Where-Object { $_ -match 'ikke eksplisitt referert' })
    Assert-True ($policyWarnings.Count -eq 8) 'included and excluded location IDs are recognized but All is not an explicit reference'
    Assert-True (@($policyWarnings | Where-Object { $_ -match 'Blocklist-03' }).Count -eq 1) 'unreferenced existing location is reported'
    Assert-True (@($policyWarnings | Where-Object { $_ -match 'Blocklist-01|Blocklist-02' }).Count -eq 0) 'referenced locations are not reported'

    Initialize-TestRun $shortList $existing
    $global:HelseCertTestState.failPolicyEnumeration = $true
    try {
        & $testScript
        throw 'Expected policy enumeration to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'kontroll av Conditional Access-policyer feilet.*Policy enumeration failed' -and $global:HelseCertTestState.writes.Count -eq 10) 'policy read failure is explicit after updates'
    }

    Initialize-TestRun $smallList @($existing[0], $existing[2], [pscustomobject]@{ Id = 'unrelated'; DisplayName = 'HelseCERT-Blocklist-other' })
    & $testScript
    Assert-True (@($global:HelseCertTestState.writes | Where-Object Operation -eq 'update').Count -eq 2) 'matching existing locations are updated'
    Assert-True (@($global:HelseCertTestState.writes | Where-Object Operation -eq 'create').Count -eq 8) 'missing locations are created'
    Assert-True ($global:HelseCertTestState.writes[0].Id -eq $existing[0].Id -and $global:HelseCertTestState.writes[2].Id -eq $existing[2].Id) 'mixed run preserves matching IDs'

    Initialize-TestRun $shortList $existing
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

    Initialize-TestRun $shortList $existing
    & $testScript
    Assert-True ($global:HelseCertTestState.writes.Count -eq 20 -and $global:HelseCertTestState.writes[19].Body.IpRanges[0].CidrAddress -in $shortCidrs) 'existing surplus locations are updated after shrink'

    $duplicate = [pscustomobject]@{ Id = 'other-id'; DisplayName = 'helsecert-blocklist-01' }
    Initialize-TestRun $shortList ($existing + $duplicate)
    try {
        & $testScript
        throw 'Expected duplicate names to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Flere Named Locations heter') 'duplicate names rejected'
        Assert-True ($global:HelseCertTestState.writes.Count -eq 0) 'duplicate names cause no writes'
    }

    $countryLocation = [pscustomobject]@{ Id = 'country'; DisplayName = 'HelseCERT-Blocklist-01'; AdditionalProperties = @{ '@odata.type' = '#microsoft.graph.countryNamedLocation' } }
    Initialize-TestRun $shortList @($countryLocation)
    try {
        & $testScript
        throw 'Expected country location to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'ikke IP-basert' -and $global:HelseCertTestState.writes.Count -eq 0) 'non-IP locations cause no writes'
    }

    Initialize-TestRun $shortList
    $global:HelseCertTestState.failEnumeration = $true
    try {
        & $testScript
        throw 'Expected enumeration to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Graph enumeration failed' -and $global:HelseCertTestState.writes.Count -eq 0) 'enumeration failure stops writes'
    }

    Initialize-TestRun ''
    try {
        & $testScript
        throw 'Expected empty download to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Blokkeringslisten mangler eller er tom' -and $global:HelseCertTestState.writes.Count -eq 0) 'empty download fails without writing'
    }

    foreach ($content in @(($shortCidrs[0..9] -join "`n"), (($shortCidrs[0..9] + @($shortCidrs[0])) -join "`n"))) {
        Initialize-TestRun $content
        try {
            & $testScript
            throw 'Expected too few unique CIDRs to fail'
        }
        catch {
            Assert-True ($_.Exception.Message -match 'mer enn 10 unike' -and $global:HelseCertTestState.writes.Count -eq 0) 'ten unique CIDRs fail without Graph writes'
        }
    }

    foreach ($invalid in @('<a href="/v3">v3</a>', '192.0.2.999/32', '192.0.2.1/33', '2001:db8::/129', '192.0.2.1', 'fe80::1%1/128')) {
        Initialize-TestRun (($shortCidrs + $invalid) -join "`n")
        try {
            & $testScript
            throw 'Expected invalid CIDR to fail'
        }
        catch {
            Assert-True ($_.Exception.Message -match 'ugyldig CIDR-oppføring' -and $global:HelseCertTestState.writes.Count -eq 0) 'invalid download fails without Graph writes'
        }
    }

    foreach ($case in @(
        @{ Setting = '$AppId = '; Message = '$AppId mangler eller er tom' }
        @{ Setting = '$TenantId = not-a-guid'; Message = 'Ugyldig $TenantId' }
        @{ Setting = '$AppId = 00000000-0000-0000-0000-000000000000'; Message = 'Ugyldig $AppId' }
        @{ Setting = '$CertificateThumbprint = invalid'; Message = 'Ugyldig $CertificateThumbprint' }
        @{ Setting = '$blocklistAPIkey = DinBlocklistAPIkey'; Message = '$blocklistAPIkey har fortsatt en eksempelverdi' }
        @{ Setting = '$BlocklistFile = '; Message = '$BlocklistFile mangler eller er tom' }
        @{ Setting = '$blocklistdomain = example.com/v3'; Message = '$blocklistdomain må være et vertsnavn' }
        @{ Setting = '$blocklistdomain = https://example.com'; Message = '$blocklistdomain må være et vertsnavn' }
    )) {
        ($baseConfig + $case.Setting) | Set-Content $config
        Initialize-TestRun $shortList
        try {
            & $testScript
            throw 'Expected invalid configuration to fail'
        }
        catch {
            Assert-True ($_.Exception.Message.Contains($case.Message) -and $global:HelseCertTestState.writes.Count -eq 0) 'invalid configuration fails without Graph writes'
        }
    }
    $pwsh = (Get-Process -Id $PID).Path
    & $pwsh -NoLogo -NoProfile -NonInteractive -File $testScript 2>$null
    Assert-True ($LASTEXITCODE -ne 0) 'invalid configuration returns a non-zero process exit code'

    ($baseConfig + '$blocklistAPIkey = key=with&symbols') | Set-Content $config
    Initialize-TestRun $shortList
    & $testScript
    Assert-True ($global:HelseCertTestState.requestUri -match 'apikey=key%3Dwith%26symbols&') 'API key retains and encodes query characters'

    $legacyConfig = @($baseConfig | Where-Object { $_ -notmatch '^\$(blocklistAPIkey|BlocklistFile)\s*=' }) +
        @('$NBPpass = legacy=key', "`$NamedLocations = $download")
    $legacyConfig | Set-Content $config
    Initialize-TestRun $shortList
    & $testScript
    Assert-True ($global:HelseCertTestState.requestUri -match 'apikey=legacy%3Dkey&' -and $global:HelseCertTestState.writes.Count -eq 10) 'legacy config keys remain supported'
    Assert-True (@($global:HelseCertTestState.warnings | Where-Object { $_ -match 'utdatert' }).Count -eq 2) 'legacy config keys produce migration warnings'

    $legacyDownload = Join-Path $testDir 'legacy-blocklist.txt'
    ($baseConfig + @('$NBPpass = oldkey', "`$NamedLocations = $legacyDownload")) | Set-Content $config
    Initialize-TestRun $shortList
    & $testScript
    Assert-True ($global:HelseCertTestState.requestUri -match 'apikey=key&' -and -not (Test-Path $legacyDownload)) 'new config keys take precedence regardless of order'

    foreach ($case in @(
        @{ Setting = '$blocklistAPIkey = '; Message = '$blocklistAPIkey mangler eller er tom' }
        @{ Setting = '$BlocklistFile = '; Message = '$BlocklistFile mangler eller er tom' }
    )) {
        ($legacyConfig + $case.Setting) | Set-Content $config
        Initialize-TestRun $shortList
        try {
            & $testScript
            throw 'Expected empty new setting to fail'
        }
        catch {
            Assert-True ($_.Exception.Message.Contains($case.Message) -and $global:HelseCertTestState.writes.Count -eq 0) 'empty new setting does not silently fall back to legacy setting'
        }
    }
    $baseConfig | Set-Content $config

    Initialize-TestRun $shortList $existing
    $global:HelseCertTestState.failName = 'HelseCERT-Blocklist-02'
    try {
        & $testScript
        throw 'Expected update to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Graph update failed' -and $global:HelseCertTestState.writes.Count -eq 1) 'update failure stops further writes'
    }

    foreach ($status in @(429, 500, 502, 503, 504)) {
        Initialize-TestRun $shortList $existing
        $global:HelseCertTestState.retryName = 'HelseCERT-Blocklist-09'
        $global:HelseCertTestState.statusCode = $status
        $global:HelseCertTestState.failuresBeforeSuccess = 2
        $global:HelseCertTestState.structuredStatus = $status -eq 500
        & $testScript
        Assert-True ($global:HelseCertTestState.retryAttempts -eq 3 -and $global:HelseCertTestState.writes.Count -eq 20) 'transient failure recovers and continues updating'
        Assert-True (($global:HelseCertTestState.delays -join ',') -eq '5,10') 'retry delays increase exponentially'
    }

    foreach ($status in @(400, 500)) {
        Initialize-TestRun $shortList $existing
        $global:HelseCertTestState.retryName = 'HelseCERT-Blocklist-02'
        $global:HelseCertTestState.statusCode = $status
        $global:HelseCertTestState.failuresBeforeSuccess = 10
        try {
            & $testScript
            throw 'Expected update failure'
        }
        catch {
            Assert-True ($_.Exception.Message -match "Graph update failed Status: $status" -and $global:HelseCertTestState.writes.Count -eq 1) 'failed update propagates and stops further writes'
            $expectedAttempts = if ($status -eq 500) { 4 } else { 1 }
            Assert-True ($global:HelseCertTestState.retryAttempts -eq $expectedAttempts) 'retries are bounded and exclude permanent errors'
            $expectedDelays = if ($status -eq 500) { '5,10,20' } else { '' }
            Assert-True (($global:HelseCertTestState.delays -join ',') -eq $expectedDelays) 'no delay follows final failure'
        }
    }

    Initialize-TestRun $shortList
    $global:HelseCertTestState.failName = 'HelseCERT-Blocklist-02'
    try {
        & $testScript
        throw 'Expected create to fail'
    }
    catch {
        Assert-True ($_.Exception.Message -match 'Graph create failed' -and $global:HelseCertTestState.writes.Count -eq 1) 'create failure stops further writes'
        Assert-True ($global:HelseCertTestState.failedAttempts -eq 1 -and $global:HelseCertTestState.delays.Count -eq 0) 'creation is not retried even for HTTP 500'
    }

    Add-Content $config '$NamedLocationPrefix = Org.[test]'
    $customExisting = @(
        [pscustomobject]@{ Id = 'custom'; DisplayName = 'Org.[test]-01' }
        [pscustomobject]@{ Id = 'surplus'; DisplayName = 'Org.[test]-20' }
        [pscustomobject]@{ Id = 'regex-impostor'; DisplayName = 'Orgxt-02' }
        [pscustomobject]@{ Id = 'old-prefix'; DisplayName = 'HelseCERT-Blocklist-03' }
    )
    Initialize-TestRun $shortList $customExisting
    & $testScript
    $writes = $global:HelseCertTestState.writes
    Assert-True ($writes.Count -eq 11 -and $writes[0].Id -eq 'custom' -and $writes[0].Operation -eq 'update') 'custom prefix matches existing location'
    Assert-True ($writes[1].Body.DisplayName -eq 'Org.[test]-02' -and $writes[1].Operation -eq 'create') 'custom prefix is escaped and used for creation'
    Assert-True ($writes[10].Id -eq 'surplus' -and $writes[10].Body.IpRanges[0].CidrAddress -in $shortCidrs) 'custom-prefix surplus location is updated'
    Assert-True (@($writes | Where-Object { $_.Id -in @('regex-impostor', 'old-prefix') }).Count -eq 0) 'other prefixes are not modified'

    Add-Content $config '$NamedLocationPrefix = '
    Initialize-TestRun $shortList
    & $testScript
    Assert-True ($global:HelseCertTestState.writes.Count -eq 10 -and $global:HelseCertTestState.writes[0].Body.DisplayName -eq 'HelseCERT-Blocklist-01') 'empty prefix uses the default'

    Write-Output 'All named location tests passed.'
}
finally {
    Remove-Variable -Name HelseCertTestState -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $testDir -Recurse -Force
}
