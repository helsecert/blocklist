# M365 integrasjon for en tenant

## Introduksjon
Implementasjon av blokkeringslistene mot M365 vil forhindre flere av de større phishing-kampanjene, og lar dere automatisk søke etter vellykkede angrep. Den langsiktige løsningen på phishing vil imidlertid fortsatt være phishingresistent autentisering. 

En rekke adresser vi har i blokkeringslistene vil forsøkes brukt til innlogging på M365 som et ledd i enten kompromittering av konto, eller bruk (utnyttelse) av kompromittert konto.  

## Innhold

I denne mappen ligger 3 skripts:
 - [Update-NamedLocationsFromHelseCert.ps1](https://github.com/helsecert/blocklist/blob/master/m365-single-tenant/Update-NamedLocationsFromHelseCert.ps1): Sørger for å oppdatere Conditional Access slik innloggingsforsøk fra IP-adressene vi kjenner til blir blokkert
   - Se https://prottecio.com/2025/05/13/2025-automating-updated-named-locations-like-a-boss/ skrevet av Kim André Vaksdal for en detaljert guide 
 - [Get-SigninsFromHelseCertBlocklistIPs.ps1](https://github.com/helsecert/blocklist/blob/master/m365-single-tenant/Get-SigninsFromHelseCertBlocklistIPs.ps1): Sørger for å søke gjennom Sign-In logs og matche disse mot blokkeringslistene våre, og varsle ved treff
 - [Add-MSDefIOCFromHSBlocklist.ps1](https://github.com/helsecert/blocklist/blob/master/m365-single-tenant/Get-SigninsFromHelseCertBlocklistIPs.ps1): Skript for å laste ned blockliste fra HelseCERT og legge inn indicators i Microsoft Defender for Endpoint via API

## Komme i gang
Man trenger:

### For begge
- Windowsmaskin for å kjøre skriptene
    - De er tiltenkt kjørt via [Windows Task Scheduler](https://lazyadmin.nl/powershell/how-to-create-a-powershell-scheduled-task/)
    - Vi anbefaler å kjøre de manuelt første gang
    - Skriptene krever Powershell 7
- Applikasjon i Entra med riktige rettigheter og sertifikat for autentisering mot det
    - Se [tredjepartsguide](https://www.alitajran.com/connect-to-microsoft-graph-powershell/#h-method-2-how-to-connect-to-microsoft-graph-with-certificate-based-authentication-cba)

### For blokkeringsskript (Update-NamedLocationsFromHelseCERT.ps1)
- Skriptet oppretter eller oppdaterer IP-baserte `Named Locations` med navnene `HelseCERT-Blocklist-01`, `HelseCERT-Blocklist-02` osv.
    - Prefikset kan endres i `config.txt`, for eksempel `$NamedLocationPrefix = MinBlokkliste`. Standardverdien er `HelseCERT-Blocklist` hvis innstillingen er tom eller ikke er angitt. Skriptet legger til bindestrek og nummer, f.eks. `MinBlokkliste-01`.
    - Ved endring av prefiks, gi eksisterende lokasjoner navn med det nye prefikset før kjøring for å beholde IDene og policyreferansene. Ellers opprettes nye lokasjoner som må legges til i policyen, mens gamle lokasjoner ikke lenger oppdateres.
    - Det oppretter minst 10 lokasjoner, og øker i grupper på 10 ved behov. Hver lokasjon kan inneholde opptil 2 000 CIDR-oppføringer etter deduplisering: 20 000 oppføringer krever 10 lokasjoner, mens 23 000 krever 20.
    - Nedlastingen må inneholde mer enn 10 unike, gyldige IPv4- eller IPv6-CIDR-oppføringer. Ved ugyldige oppføringer eller for få unike oppføringer stopper skriptet før det endrer noen lokasjoner.
    - Kopier [config.example.txt](./config.example.txt) til `config.txt` og erstatt eksempelverdiene med egne verdier. Sett `$BlocklistFile` til filbanen for den nedlastede listen, og `$blocklistdomain` til et vertsnavn uten `https://`, sti eller spørreparametere. Kontroller at `$configfil` i skriptet peker til konfigurasjonsfilen.
    - Eldre konfigurasjoner med `$NBPpass` og `$NamedLocations` fungerer fortsatt i blokkeringsskriptet, men bør endres til `$blocklistAPIkey` og `$BlocklistFile`. Hvis både gamle og nye navn er angitt, brukes de nye.
    - Konfigurasjonsfilen inneholder blokklistens API-nøkkel i klartekst. Begrens filtilgangen, og ikke legg den i Git. Eksempelfilen gjelder blokkeringsskriptet; søkeskriptet bruker fortsatt `$NBPpass` og `$NamedLocations` og krever også SMTP-innstillinger. Ved felles konfigurasjon må de gamle innstillingene beholdes for søkeskriptet.
    - **Legg alle lokasjonene manuelt til i en egen `Conditional Access policy` som blokkerer pålogging fra disse lokasjonene.** Skriptet endrer ikke policyen. Nye lokasjoner må legges til også når listen vokser, ellers blir ikke alle IP-adressene blokkert.
    - Ved overgang fra en eldre versjon: gi eksisterende blokkeringslokasjoner navn etter mønsteret over før kjøring, slik at de eksisterende IDene og policyreferansene beholdes. Kontroller deretter at alle opprettede lokasjoner er lagt til i policyen. Innstillingene `$NamedLocationId` og `$NamedLocationIds` brukes ikke lenger.
    - Skriptet overskriver innholdet i alle lokasjoner som følger navnemønsteret; ikke bruk disse lokasjonene til andre formål. Ved dupliserte navn stopper skriptet uten å oppdatere lokasjonene.
    - Når listen krymper, beholdes overskytende lokasjoner, men innholdet erstattes med én adresse fra den gjeldende listen slik at gamle adresser ikke forblir blokkert. Ved en Graph-feil under oppdatering kan lokasjonene være delvis oppdatert; rett feilen og kjør skriptet på nytt.
    - Oppdateringer prøves opptil fire ganger ved HTTP 429, 500, 502, 503 eller 504, med 5, 10 og 20 sekunders ventetid. Andre feil stopper skriptet umiddelbart. Oppretting av lokasjoner prøves ikke på nytt.
    - Skriptet sender ikke e-post; overvåk feil fra den planlagte oppgaven med en egnet varslingsløsning.
    - [Tredjepartsguide](https://newhelptech.wordpress.com/2022/03/01/step-by-step-how-to-configuring-conditional-access-policy-to-restrict-access-from-specific-location-in-office-365/) for å begrense tilgang på denne måten

### For søkeskript (Get-SigninsFromHelseCertBlocklistIPs.ps1)
- Microsoft.Graph modular med tilhørende lisens for å kunne bruke [Microsoft Graph API](https://learn.microsoft.com/en-us/powershell/microsoftgraph/installation?view=graph-powershell-1.0)
- SMTP-server for e-postvarsling om funn.
