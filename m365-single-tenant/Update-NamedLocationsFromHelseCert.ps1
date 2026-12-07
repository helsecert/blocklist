<#    
.SYNOPSIS
    Script for automatisk nedhenting av blockliste og oppdatering av Named Locations i Conditional Access

.DESCRIPTION
    Laster ned blockliste  fra Helse- og KommuneCERT
    Kobler til Microsoft Graph
    Fordeler blokkeringslisten på Named Locations i Conditional Access

    Scriptet er laga for å kjøres som oppgave i Windows Task Scheduler
    Scriptet krever ein app registrert i Azure AD med følgende API tilganger:
    - Policy.Read.All
    - Policy.ReadWrite.ConditionalAccess
    Scriptet anbefales kjørt en gang i timen.

.NOTES
    Version:        0.7
    Author:         Sopra Steria, SysIKT KO, HelseCERT-Marius
    Updated date:  2026-12-07

    Takk til Alexander Filipin for utgangspunktet til scriptet:
    https://github.com/AlexFilipin/ConditionalAccess/blob/master/Deploy-NamedLocations.ps1

    NB! NB! NB!

    Om ein er ukjent med CA, så lag først ein break-glas konto så ein ikkje stenger seg sjølv ute frå tenanten ved ein feil!
    https://learn.microsoft.com/en-us/entra/identity/role-based-access-control/security-emergency-access

    Denne versjonen av scriptet er tilpassa for å kunne brukes av medlemmer av Nasjonalt beskyttelsesprogram (NBP), 
    men har blitt utvikla for å passe inn i SysIKT KO sitt driftsmiljø, og ein må rekne med å måtte gjere lokale tilpassingar.
    Helse- og KommuneCERT mottar gjerne oppdaterte versjoner av scriptet frå andre medlemmer som vil bidra til å forbedre det.

    Variablane må settes i fila config.txt før kjøring av scriptet. Denne er referert til i linje 79 i koden.
    Det anbefales å kjøre scriptet manuelt første gang for å sjekke at det fungerer som forventa.

    Scriptet krever at det blir oppretta ein applikasjon i Entra med riktige rettigheter, samt eit sertifikat som blir brukt til autentisering.
    https://www.alitajran.com/connect-to-microsoft-graph-powershell/#h-method-2-how-to-connect-to-microsoft-graph-with-certificate-based-authentication-cba

    Det anbefales å først kjøre scriptet manuelt for å sjekke at det fungerer slik det skal,
    når det er gjort setter man opp ein Scheduled task på ein server:
    https://lazyadmin.nl/powershell/how-to-create-a-powershell-scheduled-task/
    Obs! Brukaren som kjører scriptet må ha sertifikatet oppretta i førre steg i sin personlige sert-store.

    Scriptet oppretter eller oppdaterer HelseCERT-Blocklist-01 til -10, og oppretter ti til ved behov.
    Prefikset HelseCERT-Blocklist kan endres med $NamedLocationPrefix i config.txt.
    Nedlastingen må inneholde mer enn 10 unike, gyldige CIDR-oppføringer før lokasjonene oppdateres.
    Hver Named Location kan inneholde opptil 2000 IP-områder. Alle lokasjonene må legges til manuelt i ein Conditional Access policy.
    Scriptet varsler om lokasjoner som ikke er eksplisitt referert i noen Conditional Access policy.
    Eksisterende lokasjoner som skal videreføres må få navn etter dette mønsteret før scriptet kjøres.
    https://newhelptech.wordpress.com/2022/03/01/step-by-step-how-to-configuring-conditional-access-policy-to-restrict-access-from-specific-location-in-office-365/ (berre ikkje velg land!)


    Potensielle forbedringer:
    - Logging
    - Varsling ved feil, for eksempel via Microsoft Graph, Teams eller API
    - Kjøre scriptet som en Azure Automation istadenfor i Task Scheduler
    - Fjerne klartekst brukarnavn og passord
    - Array av public ip-adresser/ipnett mot blocklista og varsling på dette, for virksomheter som har fleire public ip-adresser i bruk.
    - Støtte bruk av proxy for nedlasting av blokkeringslister
    
    Mtp. bruk av proxy kan kode som dette kan benyttes:

    $ProxyServer = 'http://proxy.virksomhet.local:3128'
    #ved autentisert proxy, og spesifikt brukernavn og passord for proxy, bruk -ProxyCredential parameteret (med credential som argument) til Invoke-WebRequest linja.
    #ved autentisert proxy, og credential til bruker som kjører scriptet også brukes for proxy, bruk -UseDefaultCredentials  som parameter (uten argument) til Invoke-Webrequest linja.
    if ($proxyserver) {
        Invoke-WebRequest -Uri $blocklisturl -Proxy $ProxyServer | Select-Object -ExpandProperty Content | Out-File $BlocklistFile
    }
    else {
        Invoke-WebRequest -Uri $blocklisturl | Select-Object -ExpandProperty Content | Out-File $BlocklistFile
    }

#>


############################################################################################################
# Variabel som kan endrast
############################################################################################################

# lokasjon for konfigurasjon for scriptet
$configfil = "C:\Scripts\_Task scheduler\config.txt"

############################################################################################################
# Slutt: Variabel som kan endrast
############################################################################################################

# Henter inn configdata fra filen config.txt

$TenantId = $AppId = $CertificateThumbprint = $blocklistAPIkey = $BlocklistFile = $blocklistdomain = $NamedLocationPrefix = $null
$NBPpass = $NamedLocations = $null
$hasBlocklistAPIkey = $hasBlocklistFile = $false
Get-Content $configfil -ErrorAction Stop | ForEach-Object {
  $key, $val = $_ -split '=', 2
  if($val -ne $null) {
    $key = $key.Trim()
    $val = $val.Trim()
    if ($key -eq '$TenantId') { $TenantId=$val } 
    elseif ($key -eq '$AppId') { $AppId=$val } 
    elseif ($key -eq '$CertificateThumbprint') { $CertificateThumbprint=$val } 
    elseif ($key -eq '$blocklistAPIkey') { $blocklistAPIkey=$val; $hasBlocklistAPIkey=$true }
    elseif ($key -eq '$BlocklistFile') { $BlocklistFile=$val; $hasBlocklistFile=$true }
    elseif ($key -eq '$NBPpass') { $NBPpass=$val }
    elseif ($key -eq '$NamedLocations') { $NamedLocations=$val }
    elseif ($key -eq '$blocklistdomain') { $blocklistdomain=$val }
    elseif ($key -eq '$NamedLocationPrefix') { $NamedLocationPrefix=$val }
  }
}
if (-not $hasBlocklistAPIkey -and $null -ne $NBPpass) {
    $blocklistAPIkey = $NBPpass
    Write-Warning 'Konfigurasjonsvariabel $NBPpass er utdatert; bruk $blocklistAPIkey.'
}
if (-not $hasBlocklistFile -and $null -ne $NamedLocations) {
    $BlocklistFile = $NamedLocations
    Write-Warning 'Konfigurasjonsvariabel $NamedLocations er utdatert; bruk $BlocklistFile.'
}
if ([string]::IsNullOrWhiteSpace($NamedLocationPrefix)) { $NamedLocationPrefix = 'HelseCERT-Blocklist' }

# Sjekker konfigurasjonen før kjøring
$requiredSettings = @{
    '$TenantId' = $TenantId
    '$AppId' = $AppId
    '$CertificateThumbprint' = $CertificateThumbprint
    '$blocklistAPIkey' = $blocklistAPIkey
    '$BlocklistFile' = $BlocklistFile
    '$blocklistdomain' = $blocklistdomain
}
foreach ($setting in $requiredSettings.GetEnumerator()) {
    if ([string]::IsNullOrWhiteSpace($setting.Value)) {
        throw "Konfigurasjonsvariabel $($setting.Key) mangler eller er tom."
    }
}
$guid = [guid]::Empty
if (-not [guid]::TryParse($TenantId, [ref]$guid) -or $guid -eq [guid]::Empty) { throw 'Ugyldig $TenantId i konfigurasjonen.' }
if (-not [guid]::TryParse($AppId, [ref]$guid) -or $guid -eq [guid]::Empty) { throw 'Ugyldig $AppId i konfigurasjonen.' }
if ($TenantId -eq '12345678-abcd-1234-abcd-0123456789abcd' -or $AppId -eq '12345678-1234-abcd-1234-0123456789abcd') {
    throw 'TenantId eller AppId har fortsatt en eksempelverdi.'
}
if ($CertificateThumbprint -notmatch '^[0-9a-fA-F]{40}$') { throw 'Ugyldig $CertificateThumbprint i konfigurasjonen.' }
if ($blocklistAPIkey -in @('DinBlocklistAPIkey', 'DittNbpBlocklistPassord')) { throw '$blocklistAPIkey har fortsatt en eksempelverdi.' }
if ($blocklistdomain -eq 'blocklistdomain.local' -or $blocklistdomain -match '[/\\?#@\s]') {
    throw '$blocklistdomain må være et vertsnavn uten protokoll, sti eller spørreparametere.'
}
$blocklistHost = $null
if (-not [uri]::TryCreate("https://$blocklistdomain/", [System.UriKind]::Absolute, [ref]$blocklistHost) -or
    [uri]::CheckHostName($blocklistHost.Host) -eq [System.UriHostNameType]::Unknown) {
    throw 'Ugyldig $blocklistdomain i konfigurasjonen.'
}

# Sett parameter for nedlasting av blocklist fra Helse og KommuneCERT
$blocklisturl = "https://$blocklistdomain/v3?apikey="+ [uri]::EscapeDataString($blocklistAPIkey) +"&format=list_cidr&type=ipv4&type=ipv4_cidr&type=ipv6&type=ipv6_cidr&list_name=auth&list_name=default"

# Sjekker om blokklistefila finnes fra før, vis ikkje opprette den
if(!(Test-Path $BlocklistFile)) {New-Item -Path $BlocklistFile -ItemType File -Force -ErrorAction Stop}

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Identity.SignIns

#region connect
Import-Module -Name Microsoft.Graph.Authentication
Import-Module -Name Microsoft.Graph.Identity.SignIns

try { Disconnect-MgGraph -ErrorAction SilentlyContinue }catch {}
Connect-MgGraph -TenantId $TenantId -AppId $AppId -CertificateThumbprint $CertificateThumbprint -ErrorAction Stop

#endregion

# Last ned nyeste blocklist fra Helse- og KommuneCERT
Write-Host "Laster ned blocklist frå Helse- og KommuneCERT" -ForegroundColor Green
Invoke-WebRequest -Uri $blocklisturl -ErrorAction Stop | Select-Object -ExpandProperty Content | Out-File $BlocklistFile -ErrorAction Stop

# Sjekk om filen er lastet ned og ikkje tom. Dette gjøres for å unngå at scriptet overskriver Named Locations med ei tom fil.
if ((Test-Path $BlocklistFile) -and (Get-Content $BlocklistFile | Measure-Object -Line).Lines -gt 0) {
    
    $cidrs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in Get-Content $BlocklistFile -ErrorAction Stop) {
        $cidr = $line.Trim()
        if (-not $cidr) { continue }
        $parts = $cidr -split '/'
        $address = $null
        $prefixLength = 0
        if ($parts.Count -ne 2 -or -not [System.Net.IPAddress]::TryParse($parts[0], [ref]$address) -or
            $parts[1] -notmatch '^\d{1,3}$' -or -not [int]::TryParse($parts[1], [ref]$prefixLength)) {
            throw 'Blokkeringslisten inneholder en ugyldig CIDR-oppføring. Ingen Named Locations ble oppdatert.'
        }
        $maxPrefix = if ($address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) { 32 } else { 128 }
        if ($prefixLength -gt $maxPrefix -or $parts[0] -match '%' -or
            ($maxPrefix -eq 32 -and ($parts[0] -notmatch '^(\d{1,3}\.){3}\d{1,3}$' -or $parts[0] -ne $address.ToString()))) {
            throw 'Blokkeringslisten inneholder en ugyldig CIDR-oppføring. Ingen Named Locations ble oppdatert.'
        }
        $null = $cidrs.Add($cidr)
    }
    if ($cidrs.Count -le 10) {
        throw 'Blokkeringslisten må inneholde mer enn 10 unike CIDR-oppføringer. Ingen Named Locations ble oppdatert.'
    }
    $Locations = @($cidrs | Sort-Object)

    $chunkSize = 2000
    $requiredLocations = [int]([Math]::Ceiling($Locations.Count / ($chunkSize * 10)) * 10)
    $prefix = "$NamedLocationPrefix-"
    $locationNamePattern = '^' + [regex]::Escape($prefix) + '(0[1-9]|[1-9][0-9]+)$'
    $existingLocations = @{}
    foreach ($location in @(Get-MgIdentityConditionalAccessNamedLocation -All -ErrorAction Stop)) {
        if ($location.DisplayName -notmatch $locationNamePattern) { continue }
        $index = 0
        if (-not [int]::TryParse($Matches[1], [ref]$index)) {
            throw "Ugyldig indeks i Named Location $($location.DisplayName)."
        }
        if ($existingLocations.ContainsKey($index)) {
            throw "Flere Named Locations heter $($location.DisplayName). Ingen Named Locations ble oppdatert."
        }
        if (-not $location.Id) {
            throw "Named Location $($location.DisplayName) mangler ID. Ingen Named Locations ble oppdatert."
        }
        if ($location.AdditionalProperties -and $location.AdditionalProperties['@odata.type'] -and
            $location.AdditionalProperties['@odata.type'] -ne '#microsoft.graph.ipNamedLocation') {
            throw "Named Location $($location.DisplayName) er ikke IP-basert. Ingen Named Locations ble oppdatert."
        }
        $existingLocations[$index] = $location
    }

    $allRanges = @(
    # Loop gjennom alle ipane i csv filen
    foreach ($Location in $Locations) {
        $IpRanges = @{}
        if ($Location -match ":") {
            write-host "Legger til IPv6:" $Location -ForegroundColor Yellow
            # Finner IPv6 (inneholder kolon)
            $IpRanges.add("@odata.type", "#microsoft.graph.iPv6CidrRange")
        }
        else {
            write-host "Legger til IPv4:" $Location -ForegroundColor Yellow
            $IpRanges.add("@odata.type", "#microsoft.graph.iPv4CidrRange")
        }
        $IpRanges.add("CidrAddress", $Location)
        $IpRanges
    }
    )

    # Overskytende lokasjoner får en oppføring fra listen for å fjerne gamle IP-områder.
    $indices = @(1..$requiredLocations) + @($existingLocations.Keys | Where-Object { $_ -gt $requiredLocations } | Sort-Object)
    $managedLocations = @()
    foreach ($index in $indices) {
        $displayName = $prefix + ('{0:00}' -f $index)
        $start = ($index - 1) * $chunkSize
        $ranges = @(
            if ($start -lt $allRanges.Count) {
                $end = [Math]::Min($start + $chunkSize - 1, $allRanges.Count - 1)
                $allRanges[$start..$end]
            }
            else {
                $allRanges[0]
            }
        )
        $params = @{
            "@odata.type" = "#microsoft.graph.ipNamedLocation"
            DisplayName = $displayName
            isTrusted = $false
            IpRanges = @($ranges)
        }

        if ($existingLocations.ContainsKey($index)) {
            $locationId = $existingLocations[$index].Id
            write-host "Oppdaterer Named Location $displayName med $($ranges.Count) IP-områder" -ForegroundColor Green
            for ($attempt = 1; $attempt -le 4; $attempt++) {
                try {
                    Update-MgIdentityConditionalAccessNamedLocation -NamedLocationId $existingLocations[$index].Id -BodyParameter $params -ErrorAction Stop
                    break
                }
                catch {
                    $statusCode = $null
                    if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response -and
                        $_.Exception.Response.PSObject.Properties['StatusCode']) {
                        $statusCode = [int]$_.Exception.Response.StatusCode
                    }
                    elseif ($_.Exception.PSObject.Properties['StatusCode']) {
                        $statusCode = [int]$_.Exception.StatusCode
                    }
                    elseif (($_ | Out-String) -match 'Status:\s*(\d{3})\b') {
                        $statusCode = [int]$Matches[1]
                    }
                    if ($statusCode -notin @(429, 500, 502, 503, 504) -or $attempt -eq 4) { throw }

                    $delay = 5 * [Math]::Pow(2, $attempt - 1)
                    Write-Warning "Midlertidig Graph-feil ($statusCode) ved oppdatering av $displayName. Forsøk $attempt/4; prøver igjen om $delay sekunder."
                    Start-Sleep -Seconds $delay
                }
            }
        }
        else {
            write-host "Oppretter Named Location $displayName med $($ranges.Count) IP-områder" -ForegroundColor Green
            $createdLocation = New-MgIdentityConditionalAccessNamedLocation -BodyParameter $params -ErrorAction Stop
            if (-not $createdLocation.Id) {
                throw "Named Location $displayName ble opprettet, men Graph returnerte ingen ID. Kontroller lokasjonen før ny kjøring."
            }
            $locationId = $createdLocation.Id
        }
        $managedLocations += [pscustomobject]@{ DisplayName = $displayName; Id = $locationId }
    }

    try {
        $policies = @(Get-MgIdentityConditionalAccessPolicy -All -ErrorAction Stop)
    }
    catch {
        throw "Named Locations ble oppdatert, men kontroll av Conditional Access-policyer feilet: $($_.Exception.Message)"
    }
    $referencedIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($policy in $policies) {
        if ($policy.Conditions -and $policy.Conditions.Locations) {
            foreach ($id in @($policy.Conditions.Locations.IncludeLocations) + @($policy.Conditions.Locations.ExcludeLocations)) {
                if (-not [string]::IsNullOrWhiteSpace($id)) { $null = $referencedIds.Add($id) }
            }
        }
    }
    foreach ($location in $managedLocations) {
        if (-not $referencedIds.Contains($location.Id)) {
            Write-Warning "Named Location $($location.DisplayName) (ID: $($location.Id)) er ikke eksplisitt referert i noen Conditional Access-policy. Legg den til i blokkeringspolicyen."
        }
    }
} 

else {
    throw 'Blokkeringslisten mangler eller er tom. Ingen Named Locations ble oppdatert.'
}

#region disconnect
try { 
write-host "Kobler fra MgGraph" -ForegroundColor Green
Disconnect-MgGraph -ErrorAction SilentlyContinue 
}catch {}
#endregion
