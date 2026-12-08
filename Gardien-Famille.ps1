# ==========================================================
#  GARDIEN FAMILLE - application parent (Windows 11)
#  - un profil par enfant (ajout / suppression depuis l'appli)
#  - sites autorises, blocages temporaires ou durables
#  - coupure d'internet, temps d'ecran, plages horaires
#  - historique des connexions, recherches, tentatives
#  Reservee au compte administrateur du parent.
#  Installation : double-clic sur Installer-Gardien.cmd
# ==========================================================
# GARDIEN-VERSION 1.7
param([switch]$Moteur, [switch]$Serveur, [switch]$Installer, [switch]$Desinstaller, [switch]$SansMaj)
$ErrorActionPreference = 'Stop'

$Version        = '1.7'
$PortWeb        = 8766
$NomTacheWeb    = 'GardienFamille-Serveur'
$UrlMiseAJour   = 'https://raw.githubusercontent.com/Estawa/gardien-famille/main/'
$NomScript      = 'Gardien-Famille.ps1'
$Dossier        = Join-Path $env:ProgramData 'GardienFamille'
$DossierAncien  = Join-Path $env:ProgramData 'GardienMaely'
$FichierConf    = Join-Path $Dossier 'config.json'
$FichierJournal = Join-Path $Dossier 'journal.txt'
$FichierEtat    = Join-Path $Dossier 'etat.txt'
$NomTache       = 'GardienFamille-Moteur'
$NomRegleBase   = 'GardienFamille-Coupure-'
$Fr             = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
$Inv            = [Globalization.CultureInfo]::InvariantCulture
$SitesParDefaut = @('vikidia.org','lumni.fr','education.gouv.fr','estawa.github.io','vercel.app','office.com','live.com','microsoftonline.com','login.microsoft.com')

# Noms techniques de Windows/Microsoft ignores dans l'onglet "tentatives reseau"
$Bruit = '(^|\.)(microsoft\.com|windows\.com|windowsupdate\.com|msftconnecttest\.com|msedge\.net|azure\.com|azureedge\.net|trafficmanager\.net|office\.net|office365\.com|msn\.com|bing\.com|bing\.net|live\.com|skype\.com|akamaiedge\.net|akadns\.net|digicert\.com|gstatic\.com|local|lan|arpa|localhost)$'

function Test-Admin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---------- Elevation automatique (sauf tache planifiee) ----------
if (-not $Moteur -and -not $Serveur -and -not (Test-Admin)) {
    $arg = '-NoProfile -ExecutionPolicy Bypass '
    if (-not $Installer -and -not $Desinstaller) { $arg += '-WindowStyle Hidden ' }
    $arg += '-File "' + $PSCommandPath + '"'
    if ($Installer)    { $arg += ' -Installer' }
    if ($Desinstaller) { $arg += ' -Desinstaller' }
    if ($SansMaj)      { $arg += ' -SansMaj' }
    Start-Process powershell.exe -ArgumentList $arg -Verb RunAs
    exit
}

# ================== OUTILS ==================
function Ecrire-Journal([string]$texte) {
    try {
        if (-not (Test-Path $Dossier)) { New-Item $Dossier -ItemType Directory -Force | Out-Null }
        Add-Content -Path $FichierJournal -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm', $Inv) + '  ' + $texte) -Encoding UTF8
    } catch { }
}

function Vers-Texte($d) { if ($d) { return $d.ToString('yyyy-MM-dd HH:mm:ss', $Inv) } else { return $null } }
function Depuis-Texte($t) { if ($t) { return [datetime]::ParseExact([string]$t, 'yyyy-MM-dd HH:mm:ss', $Inv) } else { return $null } }

function Normaliser-Domaine([string]$t) {
    $t = $t.Trim().ToLower()
    $t = $t -replace '^[a-z]+://', ''
    $t = ($t -split '[/?#:]')[0]
    $t = $t -replace '^www\.', ''
    $t = $t.Trim('.')
    if ($t -notmatch '^[a-z0-9][a-z0-9\-\.]*\.[a-z]{2,}$') { return $null }
    return $t
}

function Format-Duree([TimeSpan]$d) {
    if ($d.TotalMinutes -lt 1) { return "moins d'1 min" }
    if ($d.TotalHours -lt 1) { return ('{0} min' -f [int]$d.Minutes) }
    return ('{0} h {1:00} min' -f [int][math]::Floor($d.TotalHours), [int]$d.Minutes)
}

function Texte-Duree([int]$minutes) {
    if ($minutes -le 0) { return 'sans limite' }
    return (Format-Duree ([TimeSpan]::FromMinutes($minutes)))
}

# ================== CONFIGURATION (PROFILS) ==================
function Nouveau-Profil([string]$nom, [string]$compte) {
    $sites = @()
    foreach ($d in $SitesParDefaut) { $sites += [pscustomobject]@{ domaine = $d; expire = $null; pause = $null } }
    return [pscustomobject]@{
        nom = $nom; compte = $compte; sites = $sites
        coupure_active = $false; coupure_jusqua = $null
        temps_actif = $false; min_semaine = 120; min_weekend = 180
        heure_debut = '08:00'; heure_fin = '20:30'
        bonus_date = $null; bonus_min = 0
        depuis_cx = $null; depuis_hist = $null; depuis_tent = $null; histo_masques = @()
    }
}

function Completer-Profil($p) {
    $defauts = [ordered]@{
        coupure_active = $false; coupure_jusqua = $null
        temps_actif = $false; min_semaine = 120; min_weekend = 180
        heure_debut = '08:00'; heure_fin = '20:30'
        bonus_date = $null; bonus_min = 0
        depuis_cx = $null; depuis_hist = $null; depuis_tent = $null; histo_masques = @()
    }
    foreach ($k in $defauts.Keys) {
        if (-not ($p.PSObject.Properties.Name -contains $k)) { Add-Member -InputObject $p -NotePropertyName $k -NotePropertyValue $defauts[$k] }
    }
    $p.sites = @($p.sites)
    return $p
}

function Compte-Probable([string]$motif) {
    $w = Get-CimInstance Win32_UserProfile | Where-Object { $_.LocalPath -match $motif -and -not $_.Special } | Select-Object -First 1
    if ($w) { return (Split-Path $w.LocalPath -Leaf) }
    return 'maely'
}

function Sites-DepuisEdge([string]$compte) {
    # sites deja autorises dans Edge pour ce compte (regles posees par une ancienne version ou le script de verrou)
    $res = @()
    $pw = Trouver-ProfilWin $compte
    if (-not $pw) { return $res }
    $script:impo = @()
    try {
        Avec-Profil $pw { param($racine)
            $k = "$racine\Software\Policies\Microsoft\Edge\URLAllowlist"
            if (Test-Path $k) {
                $kk = Get-Item $k
                foreach ($n in $kk.GetValueNames()) { $script:impo += [string]$kk.GetValue($n) }
            }
        }
    } catch { }
    foreach ($v in $script:impo) {
        $t = ($v -replace '^\[\*\.\]', '') -replace '^\*\.', ''
        $d = Normaliser-Domaine $t
        if ($d -and ($res -notcontains $d)) { $res += $d }
    }
    return $res
}

function Profil-Avec-Import([string]$nom, [string]$compte) {
    $np = Nouveau-Profil $nom $compte
    $imp = @(Sites-DepuisEdge $compte)
    if ($imp.Count -gt 0) {
        $np.sites = @($imp | ForEach-Object { [pscustomobject]@{ domaine = $_; expire = $null; pause = $null } })
    }
    return $np
}

function Lire-Config {
    $c = $null
    $chemin = $FichierConf
    if (-not (Test-Path $chemin)) { $chemin = Join-Path $DossierAncien 'config.json' }
    if (Test-Path $chemin) {
        try { $c = Get-Content $chemin -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $c = $null }
    }
    if (-not $c) { return [pscustomobject]@{ version = 2; profils = @() } }
    if (-not ($c.PSObject.Properties.Name -contains 'profils')) {
        # ancien format (une seule enfant) : migration en profil
        $p = Nouveau-Profil 'Maëly' (Compte-Probable 'ma.?ly')
        $p.sites = @($c.sites)
        $p.coupure_active = [bool]$c.coupure_active
        $p.coupure_jusqua = $c.coupure_jusqua
        $c = [pscustomobject]@{ version = 2; profils = @($p) }
    }
    $liste = @()
    foreach ($p in @($c.profils)) { $liste += (Completer-Profil $p) }
    $c.profils = $liste
    return $c
}

function Sauver-Config($c) {
    if (-not (Test-Path $Dossier)) { New-Item $Dossier -ItemType Directory -Force | Out-Null }
    $c | ConvertTo-Json -Depth 6 | Set-Content -Path $FichierConf -Encoding UTF8
}

function Lire-Etat {
    $h = @{}
    if (Test-Path $FichierEtat) {
        foreach ($l in (Get-Content $FichierEtat -Encoding UTF8)) {
            $i = $l.IndexOf('=')
            if ($i -gt 0) { $h[$l.Substring(0, $i)] = $l.Substring($i + 1) }
        }
    }
    return $h
}

function Sauver-Etat($h) {
    $lignes = @()
    foreach ($k in $h.Keys) { $lignes += ($k + '=' + $h[$k]) }
    Set-Content -Path $FichierEtat -Value $lignes -Encoding UTF8
}

function Site-Actif($s, $maintenant) {
    $e = Depuis-Texte $s.expire
    $p = Depuis-Texte $s.pause
    if ($e -and $e -le $maintenant) { return $false }
    if ($p -and $p -gt $maintenant) { return $false }
    return $true
}

function Est-Autorise([string]$hote, $actifs) {
    foreach ($d in $actifs) {
        if ($hote -eq $d -or $hote.EndsWith('.' + $d)) { return $true }
    }
    return $false
}

function Trouver-ProfilWin([string]$compte) {
    Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special -and ((Split-Path $_.LocalPath -Leaf) -ieq $compte) } | Select-Object -First 1
}

function Lister-Comptes {
    $res = @()
    $w = @(Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special })
    foreach ($x in $w) {
        $n = Split-Path $x.LocalPath -Leaf
        if ($n -and ($n -ine $env:USERNAME)) { $res += $n }
    }
    return $res
}

function Compte-EstAdmin([string]$compte) {
    try {
        foreach ($m in (Get-LocalGroupMember -SID 'S-1-5-32-544')) {
            if ((($m.Name -split '\\')[-1]) -ieq $compte) { return $true }
        }
    } catch { }
    return $false
}

# ================== SESSIONS WINDOWS (WTS) ==================
function Ajouter-TypeWts {
    if (([System.Management.Automation.PSTypeName]'Wts').Type) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class Wts {
  [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSEnumerateSessions(IntPtr h, int reserved, int version, out IntPtr info, out int count);
  [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);
  [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSQuerySessionInformation(IntPtr h, int id, int cls, out IntPtr buf, out int bytes);
  [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSLogoffSession(IntPtr h, int id, bool wait);
  [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WTSSendMessage(IntPtr h, int id, string title, int titleLen, string msg, int msgLen, int style, int timeout, out int response, bool wait);
  [StructLayout(LayoutKind.Sequential)] struct INFO { public int SessionId; public IntPtr WinStationName; public int State; }
  public static List<string[]> Liste() {
    List<string[]> res = new List<string[]>();
    IntPtr p; int n;
    if (!WTSEnumerateSessions(IntPtr.Zero, 0, 1, out p, out n)) { return res; }
    int size = Marshal.SizeOf(typeof(INFO));
    for (int i = 0; i < n; i++) {
      INFO s = (INFO)Marshal.PtrToStructure(new IntPtr(p.ToInt64() + (long)i * size), typeof(INFO));
      string user = "";
      IntPtr b; int bytes;
      if (WTSQuerySessionInformation(IntPtr.Zero, s.SessionId, 5, out b, out bytes)) { user = Marshal.PtrToStringUni(b); WTSFreeMemory(b); }
      res.Add(new string[] { s.SessionId.ToString(), user, s.State.ToString() });
    }
    WTSFreeMemory(p);
    return res;
  }
  public static bool Deconnecter(int id) { return WTSLogoffSession(IntPtr.Zero, id, false); }
  public static void Message(int id, string titre, string texte) {
    int rep;
    WTSSendMessage(IntPtr.Zero, id, titre, titre.Length * 2, texte, texte.Length * 2, 0x40, 15, out rep, false);
  }
}
"@
}

function Sessions-Utilisateur([string]$compte) {
    Ajouter-TypeWts
    $ids = @()
    foreach ($s in [Wts]::Liste()) {
        if (([string]$s[1]) -ieq $compte) { $ids += [int]$s[0] }
    }
    return $ids
}

function Session-Active([string]$compte) {
    return (@(Sessions-Utilisateur $compte).Count -gt 0)
}

function Deconnecter-Utilisateur([string]$compte, [string]$message) {
    Ajouter-TypeWts
    $ids = @(Sessions-Utilisateur $compte)
    if ($message -and $ids.Count -gt 0) {
        foreach ($id in $ids) { [Wts]::Message($id, 'Gardien Famille', $message) }
        Start-Sleep -Seconds 8
    }
    foreach ($id in $ids) { [void][Wts]::Deconnecter($id) }
    return $ids.Count
}

# ================== MOTEUR : EDGE + PARE-FEU ==================
function Avec-Profil($profil, [scriptblock]$bloc) {
    $racine = "Registry::HKEY_USERS\" + $profil.SID
    $charge = $false
    if (-not (Test-Path $racine)) {
        if ($profil.Loaded) { throw "Profil verrouille par Windows, reessaie dans un instant." }
        & reg.exe load "HKU\GardienTemp" (Join-Path $profil.LocalPath 'NTUSER.DAT') | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Impossible de charger le profil." }
        $racine = "Registry::HKEY_USERS\GardienTemp"
        $charge = $true
    }
    try { & $bloc $racine }
    finally {
        if ($charge) {
            [gc]::Collect(); Start-Sleep -Seconds 1
            & reg.exe unload "HKU\GardienTemp" | Out-Null
        }
    }
}

function Ecrire-Edge($racine, $actifs) {
    $edge  = "$racine\Software\Policies\Microsoft\Edge"
    $liste = "$edge\URLAllowlist"
    $existant = @()
    if (Test-Path $liste) {
        $k = Get-Item $liste
        $existant = @($k.GetValueNames() | Sort-Object { [int]$_ } | ForEach-Object { [string]$k.GetValue($_) })
    }
    $voulu = @($actifs)
    $meme = (($existant -join '|') -eq ($voulu -join '|'))

    if (-not (Test-Path $edge)) { New-Item $edge -Force | Out-Null }

    New-Item "$edge\URLBlocklist" -Force | Out-Null
    New-ItemProperty "$edge\URLBlocklist" -Name '1' -Value '*' -PropertyType String -Force | Out-Null

    if (-not $meme) {
        if (Test-Path $liste) { Remove-Item $liste -Recurse -Force }
        New-Item $liste -Force | Out-Null
        $i = 1
        foreach ($s in $voulu) {
            New-ItemProperty $liste -Name "$i" -Value $s -PropertyType String -Force | Out-Null
            $i++
        }
    }

    $dw = @{
        'InPrivateModeAvailability'        = 1
        'BrowserGuestModeEnabled'          = 0
        'BrowserAddProfileEnabled'         = 0
        'DeveloperToolsAvailability'       = 2
        'ForceBingSafeSearch'              = 2
        'ForceGoogleSafeSearch'            = 1
        'ForceYouTubeRestrict'             = 2
        'SmartScreenEnabled'               = 1
        'PreventSmartScreenPromptOverride' = 1
        'AllowDeletingBrowserHistory'      = 0
    }
    foreach ($k2 in $dw.Keys) { New-ItemProperty $edge -Name $k2 -Value $dw[$k2] -PropertyType DWord -Force | Out-Null }
    New-ItemProperty $edge -Name 'DnsOverHttpsMode' -Value 'off' -PropertyType String -Force | Out-Null
}

function Retirer-Edge($racine) {
    $edge = "$racine\Software\Policies\Microsoft\Edge"
    if (Test-Path $edge) { Remove-Item $edge -Recurse -Force }
}

function Regle-Coupure([string]$compte, [bool]$actif, [string]$sid) {
    $nom = $NomRegleBase + $compte
    $existe = Get-NetFirewallRule -DisplayName $nom -ErrorAction SilentlyContinue
    if ($actif -and -not $existe) {
        $sddl = "D:(A;;CC;;;$sid)"
        try {
            New-NetFirewallRule -DisplayName $nom -Direction Outbound -Action Block -LocalUser $sddl -RemoteAddress Internet -Profile Any -Enabled True | Out-Null
        } catch {
            New-NetFirewallRule -DisplayName $nom -Direction Outbound -Action Block -LocalUser $sddl -Profile Any -Enabled True | Out-Null
            Ecrire-Journal ("Coupure en mode complet pour " + $compte + " (reseau local inclus).")
        }
    }
    if (-not $actif -and $existe) {
        Remove-NetFirewallRule -DisplayName $nom -ErrorAction SilentlyContinue
    }
}

function Appliquer([bool]$force = $false) {
    $c = Lire-Config
    $now = Get-Date
    $etat = Lire-Etat
    $modifie = $false
    foreach ($p in $c.profils) {
        $reste = @()
        foreach ($s in $p.sites) {
            $e = Depuis-Texte $s.expire
            if ($e -and $e -le $now) { Ecrire-Journal ($p.nom + " : autorisation expiree : " + $s.domaine); $modifie = $true; continue }
            $pa = Depuis-Texte $s.pause
            if ($pa -and $pa -le $now) { $s.pause = $null; $modifie = $true }
            $reste += $s
        }
        $p.sites = @($reste)
        if ($p.coupure_active) {
            $j = Depuis-Texte $p.coupure_jusqua
            if ($j -and $j -le $now) {
                $p.coupure_active = $false; $p.coupure_jusqua = $null; $modifie = $true
                Ecrire-Journal ($p.nom + " : internet retabli (fin de la coupure).")
            }
        }
        $actifs = @($p.sites | Where-Object { Site-Actif $_ $now } | ForEach-Object { $_.domaine })
        $quart = [int][math]::Floor($now.Minute / 15)
        $sig = ($actifs -join ',') + '|' + [string]$p.coupure_active + '|' + $now.ToString('yyyyMMddHH') + [string]$quart
        if ((-not $force) -and ($etat[$p.compte] -eq $sig)) { continue }
        $pw = Trouver-ProfilWin $p.compte
        if (-not $pw) { Ecrire-Journal ($p.nom + " : compte Windows introuvable (" + $p.compte + ")."); continue }
        try {
            Avec-Profil $pw { param($racine) Ecrire-Edge $racine $actifs }
            Regle-Coupure $p.compte ([bool]$p.coupure_active) $pw.SID
            $etat[$p.compte] = $sig
        } catch {
            Ecrire-Journal ($p.nom + " : erreur d'application : " + $_.Exception.Message)
        }
    }
    if ($modifie) { Sauver-Config $c }
    Sauver-Etat $etat
    return $true
}

function Retirer-Profil-Windows($p) {
    Remove-NetFirewallRule -DisplayName ($NomRegleBase + $p.compte) -ErrorAction SilentlyContinue
    $pw = Trouver-ProfilWin $p.compte
    if ($pw) { try { Avec-Profil $pw { param($racine) Retirer-Edge $racine } } catch { } }
}

# ================== SESSIONS ET TEMPS D'ECRAN ==================
function Lire-Sessions([string]$compte, [int]$jours) {
    $ev = @()
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-TerminalServices-LocalSessionManager/Operational'; Id = 21,23,24,25; StartTime = (Get-Date).AddDays(-$jours) } -ErrorAction Stop
    } catch { $ev = @() }
    $liste = @()
    $courant = $null
    foreach ($e in ($ev | Sort-Object TimeCreated)) {
        $u = [string]$e.Properties[0].Value
        if ($u -notlike "*\$compte") { continue }
        if ($e.Id -eq 21 -or $e.Id -eq 25) {
            if ($courant) { $liste += [pscustomobject]@{ Debut = $courant; Fin = $null; Ouverte = $false } }
            $courant = $e.TimeCreated
        } else {
            if ($courant) { $liste += [pscustomobject]@{ Debut = $courant; Fin = $e.TimeCreated; Ouverte = $false }; $courant = $null }
        }
    }
    if ($courant) { $liste += [pscustomobject]@{ Debut = $courant; Fin = $null; Ouverte = $true } }
    return $liste
}

function Temps-Utilise([string]$compte) {
    $now = Get-Date
    $debutJour = $now.Date
    $total = [TimeSpan]::Zero
    $active = Session-Active $compte
    foreach ($s in @(Lire-Sessions $compte 2)) {
        $deb = $s.Debut
        if ($s.Fin) { $fin = $s.Fin }
        elseif ($s.Ouverte -and $active) { $fin = $now }
        else { continue }
        if ($fin -le $debutJour) { continue }
        if ($deb -lt $debutJour) { $deb = $debutJour }
        if ($fin -gt $deb) { $total += ($fin - $deb) }
    }
    return $total
}

function Autorisation-Temps($p, $now) {
    $deb = [datetime]::ParseExact([string]$p.heure_debut, 'HH:mm', $Inv)
    $fin = [datetime]::ParseExact([string]$p.heure_fin, 'HH:mm', $Inv)
    $deb = $now.Date.Add($deb.TimeOfDay)
    $fin = $now.Date.Add($fin.TimeOfDay)
    if ($now -lt $deb -or $now -gt $fin) {
        return [pscustomobject]@{ Ok = $false; Raison = ("hors de la plage horaire (" + $p.heure_debut + " - " + $p.heure_fin + ")"); Restant = [TimeSpan]::Zero }
    }
    $autorise = [int]$p.min_semaine
    if ($now.DayOfWeek -eq 'Saturday' -or $now.DayOfWeek -eq 'Sunday') { $autorise = [int]$p.min_weekend }
    if ($p.bonus_date -eq $now.ToString('yyyy-MM-dd', $Inv)) { $autorise += [int]$p.bonus_min }
    $utilise = Temps-Utilise $p.compte
    $restant = [TimeSpan]::FromMinutes($autorise) - $utilise
    $finFenetre = $fin - $now
    if ($finFenetre -lt $restant) { $restant = $finFenetre }
    if ($restant.TotalSeconds -le 0) {
        return [pscustomobject]@{ Ok = $false; Raison = "temps du jour epuise"; Restant = [TimeSpan]::Zero }
    }
    return [pscustomobject]@{ Ok = $true; Raison = ''; Restant = $restant }
}

function Controler-Temps {
    $c = Lire-Config
    $now = Get-Date
    foreach ($p in $c.profils) {
        if (-not $p.temps_actif) { continue }
        $ids = @(Sessions-Utilisateur $p.compte)
        if ($ids.Count -eq 0) { continue }
        $a = Autorisation-Temps $p $now
        if (-not $a.Ok) {
            [void](Deconnecter-Utilisateur $p.compte ("Le temps est termine (" + $a.Raison + "). Enregistre ton travail, la session se ferme."))
            Ecrire-Journal ($p.nom + " : session fermee automatiquement (" + $a.Raison + ").")
        } else {
            $m = $a.Restant.TotalMinutes
            if ($m -le 5 -and $m -gt 4) { foreach ($id in $ids) { [Wts]::Message($id, 'Gardien Famille', 'Il reste 5 minutes. Pense a enregistrer ton travail.') } }
            elseif ($m -le 1) { foreach ($id in $ids) { [Wts]::Message($id, 'Gardien Famille', 'Il reste moins d''1 minute.') } }
        }
    }
}

# ================== HISTORIQUES ==================
function Ajouter-TypeSqlite {
    if (([System.Management.Automation.PSTypeName]'Sq').Type) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class Sq {
  const string D = "winsqlite3.dll";
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_open_v2(byte[] f, out IntPtr db, int flags, IntPtr vfs);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int n, out IntPtr st, IntPtr tail);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr st);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_column_count(IntPtr st);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr st, int i);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_column_bytes(IntPtr st, int i);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr st);
  [DllImport(D, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
  public static List<string[]> Query(string file, string sql) {
    List<string[]> res = new List<string[]>();
    IntPtr db;
    if (sqlite3_open_v2(Encoding.UTF8.GetBytes(file + "\0"), out db, 1, IntPtr.Zero) != 0) { throw new Exception("ouverture impossible"); }
    try {
      IntPtr st;
      if (sqlite3_prepare_v2(db, Encoding.UTF8.GetBytes(sql + "\0"), -1, out st, IntPtr.Zero) != 0) { throw new Exception("requete impossible"); }
      try {
        int n = sqlite3_column_count(st);
        while (sqlite3_step(st) == 100) {
          string[] row = new string[n];
          for (int i = 0; i < n; i++) {
            IntPtr p = sqlite3_column_text(st, i);
            if (p == IntPtr.Zero) { row[i] = ""; }
            else {
              int len = sqlite3_column_bytes(st, i);
              byte[] b = new byte[len];
              Marshal.Copy(p, b, 0, len);
              row[i] = Encoding.UTF8.GetString(b);
            }
          }
          res.Add(row);
        }
      } finally { sqlite3_finalize(st); }
    } finally { sqlite3_close(db); }
    return res;
  }
}
"@
}

function Chrome-VersDate([string]$t) {
    $n = 0L
    if (-not [int64]::TryParse($t, [ref]$n) -or $n -le 0) { return $null }
    try { return [datetime]::FromFileTimeUtc($n * 10).ToLocalTime() } catch { return $null }
}

function Lire-HistoriqueEdge($p) {
    Ajouter-TypeSqlite
    $pw = Trouver-ProfilWin $p.compte
    if (-not $pw) { return @() }
    $base = Join-Path $pw.LocalPath 'AppData\Local\Microsoft\Edge\User Data'
    $now = Get-Date
    $actifs = @($p.sites | Where-Object { Site-Actif $_ $now } | ForEach-Object { $_.domaine })
    $res = @()
    $dossiers = @(Get-ChildItem $base -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName 'History') })
    foreach ($dir in $dossiers) {
        $src = Join-Path $dir.FullName 'History'
        $tmp = Join-Path $env:TEMP ('gf_' + [guid]::NewGuid().ToString('N'))
        try {
            $partage = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
            $in  = [IO.File]::Open($src, [IO.FileMode]::Open, [IO.FileAccess]::Read, $partage)
            $out = [IO.File]::Create($tmp)
            $in.CopyTo($out); $out.Close(); $in.Close()

            $recherches = [Sq]::Query($tmp, 'SELECT u.last_visit_time, k.term FROM keyword_search_terms k JOIN urls u ON u.id = k.url_id ORDER BY u.last_visit_time DESC LIMIT 1500')
            foreach ($r in $recherches) {
                $d = Chrome-VersDate $r[0]
                if ($d) { $res += [pscustomobject]@{ Date = $d; Type = 'Recherche'; Contenu = $r[1]; Statut = '' } }
            }
            $visites = [Sq]::Query($tmp, 'SELECT v.visit_time, u.url, u.title FROM visits v JOIN urls u ON u.id = v.url ORDER BY v.visit_time DESC LIMIT 3000')
            foreach ($r in $visites) {
                if ($r[1] -notmatch '^https?://') { continue }
                $d = Chrome-VersDate $r[0]
                if (-not $d) { continue }
                $h = ''
                try { $h = ([uri]$r[1]).Host.ToLower() } catch { }
                $statut = 'Autorise'
                if (-not (Est-Autorise $h $actifs)) { $statut = 'HORS LISTE' }
                $texte = $r[1]
                if ($r[2]) { $texte = $r[2] + '  -  ' + $h }
                $res += [pscustomobject]@{ Date = $d; Type = 'Visite'; Contenu = $texte; Statut = $statut }
            }
        } catch {
            $res += [pscustomobject]@{ Date = (Get-Date); Type = 'Erreur'; Contenu = $_.Exception.Message; Statut = '' }
        } finally {
            Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        }
    }
    return $res
}

function Lire-Tentatives($p, [int]$jours) {
    $sess = @(Lire-Sessions $p.compte $jours)
    $now = Get-Date
    $actifs = @($p.sites | Where-Object { Site-Actif $_ $now } | ForEach-Object { $_.domaine })
    $ev = @()
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-DNS-Client/Operational'; Id = 3006; StartTime = (Get-Date).AddDays(-$jours) } -MaxEvents 40000 -ErrorAction Stop
    } catch { return @() }
    $compte = @{}
    $dep = $null
    if ($p.PSObject.Properties.Name -contains 'depuis_tent') { $dep = Depuis-Texte $p.depuis_tent }
    foreach ($e in $ev) {
        $t = $e.TimeCreated
        if ($dep -and $t -le $dep) { continue }
        $dans = $false
        foreach ($s in $sess) {
            $fin = $now
            if ($s.Fin) { $fin = $s.Fin }
            if ($t -ge $s.Debut -and $t -le $fin) { $dans = $true; break }
        }
        if (-not $dans) { continue }
        $nom = ([string]$e.Properties[0].Value).ToLower().TrimEnd('.')
        if (-not $nom -or $nom -notmatch '\.') { continue }
        if ($nom -match $Bruit) { continue }
        if (Est-Autorise $nom $actifs) { continue }
        if ($compte.ContainsKey($nom)) {
            $compte[$nom].N++
            if ($t -gt $compte[$nom].Derniere) { $compte[$nom].Derniere = $t }
        } else {
            $compte[$nom] = [pscustomobject]@{ Domaine = $nom; N = 1; Derniere = $t }
        }
    }
    return @($compte.Values | Sort-Object Derniere -Descending)
}

# ================== HISTORIQUES : lignes affichables et effacement ==================
# « Effacer » masque la ligne dans Gardien (liste de lignes masquees, ou « tout avant telle date ») :
# l'historique propre d'Edge et de Windows n'est pas touche.
function Cle-Ligne([string]$genre, [datetime]$date, [string]$texte) {
    $t = $texte
    if ($t.Length -gt 120) { $t = $t.Substring(0, 120) }
    return ($genre + '|' + $date.ToString('yyyyMMddHHmmss', $Inv) + '|' + $t)
}

function Est-Masque($p, [string]$genre, [datetime]$date, [string]$cle) {
    $prop = 'depuis_' + $genre
    $d = $null
    if ($p.PSObject.Properties.Name -contains $prop) { $d = Depuis-Texte $p.$prop }
    if ($d -and $date -lt $d) { return $true }
    return (@($p.histo_masques) -contains $cle)
}

function Lignes-Historique($p, [string]$genre, [int]$jours = 7, [bool]$seulHors = $false) {
    $res = @()
    if ($genre -eq 'cx') {
        foreach ($s in (Lire-Sessions $p.compte $jours | Sort-Object Debut -Descending)) {
            $cle = Cle-Ligne 'cx' $s.Debut ''
            if (Est-Masque $p 'cx' $s.Debut $cle) { continue }
            $jour = $s.Debut.ToString('dddd dd/MM/yyyy', $Fr)
            $deb = $s.Debut.ToString('HH:mm', $Fr)
            $fin = '(en cours)'; $duree = '...'; $minutes = 0
            if ($s.Fin) {
                $d = $s.Fin - $s.Debut
                $minutes = $d.TotalMinutes
                $duree = Format-Duree $d
                $fin = $s.Fin.ToString('HH:mm', $Fr)
                if ($s.Fin.Date -ne $s.Debut.Date) { $fin = $s.Fin.ToString('dd/MM HH:mm', $Fr) }
            } elseif (-not $s.Ouverte) { $fin = '(non terminée)'; $duree = '?' }
            $res += [pscustomobject]@{ Cle = $cle; Date = $s.Debut; Jour = $jour; Debut = $deb; Fin = $fin; Duree = $duree; Minutes = $minutes
                L1 = ($s.Debut.ToString('ddd dd/MM', $Fr) + ' : ' + $deb + ' → ' + $fin); L2 = $duree; Rouge = $false }
        }
    }
    elseif ($genre -eq 'hist') {
        foreach ($l in (Lire-HistoriqueEdge $p | Sort-Object Date -Descending)) {
            if ($seulHors -and $l.Statut -ne 'HORS LISTE' -and $l.Type -ne 'Recherche') { continue }
            $cle = Cle-Ligne 'hist' $l.Date ($l.Type + ' ' + $l.Contenu)
            if (Est-Masque $p 'hist' $l.Date $cle) { continue }
            $res += [pscustomobject]@{ Cle = $cle; Date = $l.Date; Type = $l.Type; Contenu = $l.Contenu; Statut = $l.Statut
                L1 = ($l.Type + ' : ' + $l.Contenu); L2 = ($l.Date.ToString('dd/MM HH:mm', $Fr) + $(if ($l.Statut) { '  ' + $l.Statut } else { '' })); Rouge = ($l.Statut -eq 'HORS LISTE') }
        }
    }
    elseif ($genre -eq 'tent') {
        $dep = $null
        if ($p.PSObject.Properties.Name -contains 'depuis_tent') { $dep = Depuis-Texte $p.depuis_tent }
        foreach ($l in (Lire-Tentatives $p $jours)) {
            $cle = Cle-Ligne 'tent' $l.Derniere $l.Domaine
            if (Est-Masque $p 'tent' $l.Derniere $cle) { continue }
            $res += [pscustomobject]@{ Cle = $cle; Date = $l.Derniere; Domaine = $l.Domaine; N = $l.N
                L1 = $l.Domaine; L2 = ([string]$l.N + ' fois, dernière : ' + $l.Derniere.ToString('dd/MM HH:mm', $Fr)); Rouge = $true }
        }
    }
    return $res
}

function Masquer-Lignes([string]$compte, [string[]]$cles) {
    $ok = @($cles | Where-Object { $_ -match '^(cx|hist|tent)\|' -and $_.Length -le 200 } | Select-Object -First 1000)
    if ($ok.Count -eq 0) { return }
    Modifier-Compte $compte { param($p) $p.histo_masques = @(@($p.histo_masques) + $ok | Select-Object -Unique) }
}

function Tout-Masquer([string]$compte, [string]$genre) {
    if ($genre -notin @('cx', 'hist', 'tent')) { throw 'Genre inconnu.' }
    $maint = Vers-Texte (Get-Date)
    Modifier-Compte $compte { param($p)
        $prop = 'depuis_' + $genre
        $p.$prop = $maint
        $p.histo_masques = @(@($p.histo_masques) | Where-Object { -not ([string]$_).StartsWith($genre + '|') })
    }
}

# ================== MISE A JOUR AUTOMATIQUE ==================
function Verifier-MiseAJour {
    # Retourne $true si une version plus recente a ete installee.
    try {
        $inst = Join-Path $Dossier $NomScript
        if ($PSCommandPath -ne $inst) { return $false }
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $v = ([string](Invoke-WebRequest -Uri ($UrlMiseAJour + 'version.txt') -UseBasicParsing -TimeoutSec 6).Content).Trim().TrimStart([char]0xFEFF).Trim()
        if ([version]$v -le [version]$Version) { return $false }

        $tmp = Join-Path $env:TEMP 'gardien-maj.ps1'
        Invoke-WebRequest -Uri ($UrlMiseAJour + $NomScript) -OutFile $tmp -UseBasicParsing -TimeoutSec 30

        # Controles : fichier complet, syntaxe correcte, version annoncee
        $erreurs = $null; $jetons = $null
        [void][Management.Automation.Language.Parser]::ParseFile($tmp, [ref]$jetons, [ref]$erreurs)
        if ($erreurs -and $erreurs.Count -gt 0) { Ecrire-Journal "Mise a jour ignoree (fichier invalide)."; return $false }
        if (-not (Select-String -Path $tmp -Pattern '^# FIN-GARDIEN' -Quiet)) { Ecrire-Journal "Mise a jour ignoree (fichier incomplet)."; return $false }
        if (-not (Select-String -Path $tmp -Pattern ('^# GARDIEN-VERSION ' + [regex]::Escape($v) + '\s*$') -Quiet)) { Ecrire-Journal "Mise a jour ignoree (version incoherente)."; return $false }

        Copy-Item $tmp $inst -Force
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        Ecrire-Journal ("Mise a jour installee : " + $Version + " -> " + $v)
        try { Stop-ScheduledTask -TaskName $NomTacheWeb -ErrorAction SilentlyContinue; Start-ScheduledTask -TaskName $NomTacheWeb -ErrorAction SilentlyContinue } catch { }
        return $true
    } catch { return $false }
}

function Relancer-Gardien {
    $inst = Join-Path $Dossier $NomScript
    Start-Process powershell.exe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $inst + '" -SansMaj')
}

# ================== INSTALLATION ==================
function Installer-Gardien {
    Write-Host ""
    Write-Host "Installation du Gardien Famille..." -ForegroundColor Cyan
    New-Item $Dossier -ItemType Directory -Force | Out-Null
    $dest = Join-Path $Dossier $NomScript
    if ($PSCommandPath -ne $dest) { Copy-Item $PSCommandPath $dest -Force }
    & icacls.exe $Dossier /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
    Write-Host "  Dossier protege (administrateurs seulement)." -ForegroundColor Green

    # Reprise de l'ancienne version (Gardien Maely)
    $c = Lire-Config
    Sauver-Config $c
    if (Test-Path $DossierAncien) {
        $jAncien = Join-Path $DossierAncien 'journal.txt'
        if ((Test-Path $jAncien) -and -not (Test-Path $FichierJournal)) { Copy-Item $jAncien $FichierJournal -Force }
        Unregister-ScheduledTask -TaskName 'GardienMaely-Moteur' -Confirm:$false -ErrorAction SilentlyContinue
        Remove-NetFirewallRule -DisplayName 'GardienMaely-Coupure' -ErrorAction SilentlyContinue
        Remove-Item $DossierAncien -Recurse -Force -ErrorAction SilentlyContinue
        $ancienRaccourci = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Gardien Maely.lnk'
        Remove-Item $ancienRaccourci -Force -ErrorAction SilentlyContinue
        Write-Host "  Ancienne version reprise et nettoyee." -ForegroundColor Green
    }
    Write-Host ("  Profils trouves : " + @($c.profils).Count) -ForegroundColor Green

    & wevtutil.exe sl 'Microsoft-Windows-DNS-Client/Operational' /e:true /ms:20971520 | Out-Null
    Write-Host "  Journal des requetes reseau active." -ForegroundColor Green

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $dest + '" -Moteur')
    $t1 = New-ScheduledTaskTrigger -AtStartup
    $t2 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 3650)
    $princ = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $NomTache -Action $action -Trigger @($t1, $t2) -Principal $princ -Force | Out-Null
    Write-Host "  Tache automatique creee (controle chaque minute)." -ForegroundColor Green

    $actionW = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $dest + '" -Serveur')
    $paramW = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $NomTacheWeb -Action $actionW -Trigger (New-ScheduledTaskTrigger -AtStartup) -Principal $princ -Settings $paramW -Force | Out-Null
    Remove-NetFirewallRule -DisplayName 'GardienFamille-Web' -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName 'GardienFamille-Web' -Direction Inbound -Protocol TCP -LocalPort $PortWeb -Action Allow -RemoteAddress LocalSubnet -Profile Any | Out-Null
    Start-ScheduledTask -TaskName $NomTacheWeb
    Write-Host ("  Serveur telephone installe (port " + $PortWeb + ", reseau de la maison seulement).") -ForegroundColor Green

    $bureau = [Environment]::GetFolderPath('Desktop')
    $lnk = Join-Path $bureau 'Gardien Famille.lnk'
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($lnk)
    $s.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $dest + '"'
    $s.IconLocation = (Join-Path $env:SystemRoot 'System32\shell32.dll') + ',47'
    $s.Save()
    $b = [IO.File]::ReadAllBytes($lnk)
    $b[0x15] = $b[0x15] -bor 0x20
    [IO.File]::WriteAllBytes($lnk, $b)
    Write-Host "  Raccourci 'Gardien Famille' place sur TON bureau." -ForegroundColor Green

    if (@($c.profils).Count -gt 0) {
        try { [void](Appliquer $true); Write-Host "  Regles appliquees aux profils." -ForegroundColor Green }
        catch { Write-Host ("  Regles non appliquees : " + $_.Exception.Message) -ForegroundColor Yellow }
    }
    Ecrire-Journal ("Gardien Famille " + $Version + " installe.")
    Write-Host ""
    Write-Host "Termine. Ouvre le raccourci 'Gardien Famille' sur ton bureau." -ForegroundColor Cyan
}

function Retirer-Tout {
    Unregister-ScheduledTask -TaskName $NomTache -Confirm:$false -ErrorAction SilentlyContinue
    Stop-ScheduledTask -TaskName $NomTacheWeb -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $NomTacheWeb -Confirm:$false -ErrorAction SilentlyContinue
    Remove-NetFirewallRule -DisplayName 'GardienFamille-Web' -ErrorAction SilentlyContinue
    $c = Lire-Config
    foreach ($p in $c.profils) { Retirer-Profil-Windows $p }
    Ecrire-Journal "Verrou retire (tache, pare-feu, regles Edge)."
}

# ================== SERVEUR WEB (telephone / Explorateur) ==================
function Hash-Pin([string]$pin, [string]$sel) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($sel + ':' + $pin))
    return (($b | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Definir-Pin([string]$pin) {
    $c = Lire-Config
    $sel = [guid]::NewGuid().ToString('N')
    $h = Hash-Pin $pin $sel
    if ($c.PSObject.Properties.Name -contains 'pin_sel') { $c.pin_sel = $sel; $c.pin_hash = $h }
    else { Add-Member -InputObject $c -NotePropertyName pin_sel -NotePropertyValue $sel; Add-Member -InputObject $c -NotePropertyName pin_hash -NotePropertyValue $h }
    Sauver-Config $c
    Ecrire-Journal "Code d'acces telephone modifie."
}

function Modifier-Compte([string]$compte, [scriptblock]$bloc) {
    $c = Lire-Config
    foreach ($p in $c.profils) { if ($p.compte -ieq $compte) { & $bloc $p; break } }
    Sauver-Config $c
}

function Repondre($ctx, [int]$code, [string]$type, [string]$texte) {
    $b = [Text.Encoding]::UTF8.GetBytes($texte)
    $ctx.Response.StatusCode = $code
    $ctx.Response.ContentType = $type + '; charset=utf-8'
    $ctx.Response.Headers.Add('Cache-Control', 'no-store')
    $ctx.Response.ContentLength64 = $b.Length
    $ctx.Response.OutputStream.Write($b, 0, $b.Length)
    $ctx.Response.OutputStream.Close()
}

function Etat-Api {
    $c = Lire-Config
    $now = Get-Date
    $res = @()
    foreach ($p in $c.profils) {
        $sites = @()
        foreach ($s in ($p.sites | Sort-Object domaine)) {
            $pa = Depuis-Texte $s.pause
            $e = Depuis-Texte $s.expire
            $etat = 'ok'
            if ($e -and $e -le $now) { continue }
            if ($pa -and $pa -gt $now) { $etat = 'bloque' }
            $txt = ''
            if ($e) { $txt = $e.ToString('dd/MM HH:mm', $Fr) }
            $sites += [pscustomobject]@{ domaine = $s.domaine; etat = $etat; jusqua = $txt }
        }
        $j = Depuis-Texte $p.coupure_jusqua
        $jt = ''
        if ($p.coupure_active -and $j) { $jt = $j.ToString('HH:mm', $Fr) }
        $util = [int][math]::Round((Temps-Utilise $p.compte).TotalMinutes)
        $rest = $null
        $raison = ''
        if ($p.temps_actif) {
            $a = Autorisation-Temps $p $now
            $rest = [int][math]::Round($a.Restant.TotalMinutes)
            if (-not $a.Ok) { $raison = $a.Raison }
        }
        $res += [pscustomobject]@{
            nom = $p.nom; compte = $p.compte
            coupe = [bool]$p.coupure_active; coupe_jusqua = $jt
            session = (Session-Active $p.compte)
            utilise = $util; restant = $rest; raison = $raison
            temps_actif = [bool]$p.temps_actif
            sites = $sites
        }
    }
    return $res
}

function Action-Api($d) {
    $compte = [string]$d.compte
    $c = Lire-Config
    $existe = $false
    foreach ($p in $c.profils) { if ($p.compte -ieq $compte) { $existe = $true; $nom = $p.nom } }
    if ($d.action -ne 'etat' -and -not $existe) { throw 'Profil inconnu.' }
    $min = 0
    if ($d.minutes) { $min = [int]$d.minutes }
    if ($min -lt 0 -or $min -gt 100000) { throw 'Duree invalide.' }
    switch ([string]$d.action) {
        'etat' { return (Etat-Api) }
        'liste' {
            $pr = $null
            foreach ($p in $c.profils) { if ($p.compte -ieq $compte) { $pr = $p } }
            if (-not $pr) { throw 'Profil inconnu.' }
            $g = [string]$d.genre
            $jours = 7
            if ($g -eq 'cx') { $jours = 30 }
            $out = @()
            $n = 0
            foreach ($l in (Lignes-Historique $pr $g $jours ([bool]$d.seulHors))) {
                $out += [pscustomobject]@{ cle = $l.Cle; l1 = $l.L1; l2 = $l.L2; rouge = [bool]$l.Rouge }
                $n++
                if ($n -ge 300) { break }
            }
            return $out
        }
        'effacer' {
            Masquer-Lignes $compte @($d.cles | ForEach-Object { [string]$_ })
            Ecrire-Journal ($nom + " : lignes d'historique effacees depuis le telephone")
            return @{ ok = $true }
        }
        'toutEffacer' {
            Tout-Masquer $compte ([string]$d.genre)
            Ecrire-Journal ($nom + " : historique (" + [string]$d.genre + ") efface depuis le telephone")
            return @{ ok = $true }
        }
        'couper' {
            Modifier-Compte $compte { param($p)
                $p.coupure_active = $true
                if ($min -gt 0) { $p.coupure_jusqua = Vers-Texte ((Get-Date).AddMinutes($min)) } else { $p.coupure_jusqua = $null }
            }
            Ecrire-Journal ($nom + " : internet COUPE depuis le telephone (" + (Texte-Duree $min) + ")")
        }
        'retablir' {
            Modifier-Compte $compte { param($p) $p.coupure_active = $false; $p.coupure_jusqua = $null }
            Ecrire-Journal ($nom + " : internet RETABLI depuis le telephone")
        }
        'autoriser' {
            $dom = Normaliser-Domaine ([string]$d.domaine)
            if (-not $dom) { throw 'Adresse de site non valide.' }
            $exp = $null
            if ($min -gt 0) { $exp = Vers-Texte ((Get-Date).AddMinutes($min)) }
            Modifier-Compte $compte { param($p)
                $p.sites = @($p.sites | Where-Object { $_.domaine -ne $dom })
                $p.sites += [pscustomobject]@{ domaine = $dom; expire = $exp; pause = $null }
            }
            Ecrire-Journal ($nom + " : site autorise depuis le telephone : " + $dom + " (" + (Texte-Duree $min) + ")")
        }
        'bloquer' {
            $dom = Normaliser-Domaine ([string]$d.domaine)
            $fin = '9999-12-31 00:00:00'
            if ($min -gt 0) { $fin = Vers-Texte ((Get-Date).AddMinutes($min)) }
            Modifier-Compte $compte { param($p) foreach ($s in $p.sites) { if ($s.domaine -eq $dom) { $s.pause = $fin } } }
            Ecrire-Journal ($nom + " : site bloque depuis le telephone : " + $dom)
        }
        'debloquer' {
            $dom = Normaliser-Domaine ([string]$d.domaine)
            Modifier-Compte $compte { param($p) foreach ($s in $p.sites) { if ($s.domaine -eq $dom) { $s.pause = $null } } }
            Ecrire-Journal ($nom + " : site debloque depuis le telephone : " + $dom)
        }
        'retirer' {
            $dom = Normaliser-Domaine ([string]$d.domaine)
            Modifier-Compte $compte { param($p) $p.sites = @($p.sites | Where-Object { $_.domaine -ne $dom }) }
            Ecrire-Journal ($nom + " : site retire depuis le telephone : " + $dom)
        }
        'bonus' {
            if ($min -le 0) { throw 'Duree invalide.' }
            $auj = (Get-Date).ToString('yyyy-MM-dd', $Inv)
            Modifier-Compte $compte { param($p)
                if ($p.bonus_date -eq $auj) { $p.bonus_min = [int]$p.bonus_min + $min } else { $p.bonus_date = $auj; $p.bonus_min = $min }
            }
            Ecrire-Journal ($nom + " : +" + $min + " min accordees depuis le telephone")
        }
        'deconnecter' {
            [void](Deconnecter-Utilisateur $compte "Papa ferme la session. Enregistre ton travail.")
            Ecrire-Journal ($nom + " : session fermee depuis le telephone")
        }
        default { throw 'Action inconnue.' }
    }
    [void](Appliquer $true)
    return @{ ok = $true }
}

function Serveur-Traiter($ctx) {
    $req = $ctx.Request
    $chemin = $req.Url.AbsolutePath
    if ($req.HttpMethod -eq 'GET' -and ($chemin -eq '/' -or $chemin -eq '/index.html')) {
        Repondre $ctx 200 'text/html' $script:PageWeb
        return
    }
    if ($req.HttpMethod -ne 'POST') { Repondre $ctx 404 'text/plain' 'Introuvable'; return }
    $corps = ''
    $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
    $corps = $sr.ReadToEnd()
    $d = $null
    try { $d = $corps | ConvertFrom-Json } catch { Repondre $ctx 400 'application/json' '{"erreur":"requete invalide"}'; return }
    $ip = [string]$req.RemoteEndPoint.Address
    $now = Get-Date

    if ($chemin -eq '/api/login') {
        $e = $script:Echecs[$ip]
        if ($e -and $e.N -ge 5 -and $e.Fin -gt $now) { Repondre $ctx 429 'application/json' '{"erreur":"Trop d essais, attends 5 minutes."}'; return }
        $c = Lire-Config
        if (-not ($c.PSObject.Properties.Name -contains 'pin_hash') -or -not $c.pin_hash) { Repondre $ctx 403 'application/json' '{"erreur":"Aucun code defini dans Gardien (onglet Outils)."}'; return }
        if ((Hash-Pin ([string]$d.pin) $c.pin_sel) -eq $c.pin_hash) {
            $script:Echecs.Remove($ip)
            $t = [guid]::NewGuid().ToString('N')
            $script:Tokens[$t] = $now.AddHours(8)
            Repondre $ctx 200 'application/json' (@{ token = $t } | ConvertTo-Json -Compress)
        } else {
            if (-not $e -or $e.Fin -le $now) { $e = [pscustomobject]@{ N = 0; Fin = $now.AddMinutes(5) } }
            $e.N++
            $script:Echecs[$ip] = $e
            Ecrire-Journal ("Code telephone errone depuis " + $ip)
            Repondre $ctx 401 'application/json' '{"erreur":"Code incorrect."}'
        }
        return
    }

    $tok = [string]$req.Headers['X-Token']
    if (-not $tok -or -not $script:Tokens.ContainsKey($tok) -or $script:Tokens[$tok] -le $now) {
        Repondre $ctx 401 'application/json' '{"erreur":"session"}'
        return
    }
    if ($chemin -ne '/api/action') { Repondre $ctx 404 'text/plain' 'Introuvable'; return }
    try {
        $r = Action-Api $d
        $json = ConvertTo-Json -InputObject @($r) -Depth 6 -Compress
        if ($d.action -ne 'etat' -and $d.action -ne 'liste') { $json = '[{"ok":true}]' }
        Repondre $ctx 200 'application/json' $json
    } catch {
        $m = ($_.Exception.Message -replace '"', "'")
        Repondre $ctx 400 'application/json' ('{"erreur":"' + $m + '"}')
    }
}

function Serveur-Lancer {
    $script:Tokens = @{}
    $script:Echecs = @{}
    $script:PageWeb = $PageHtml
    $l = New-Object Net.HttpListener
    $l.Prefixes.Add("http://+:$PortWeb/")
    $l.Start()
    Ecrire-Journal ("Serveur telephone demarre (port " + $PortWeb + ").")
    while ($l.IsListening) {
        $ctx = $l.GetContext()
        try { Serveur-Traiter $ctx }
        catch { try { Repondre $ctx 500 'application/json' '{"erreur":"interne"}' } catch { } }
    }
}

$PageHtml = @'
<!DOCTYPE html>
<html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Gardien Famille</title>
<style>
body{font-family:system-ui,sans-serif;margin:0;background:#f2f4f7;color:#111}
header{background:#1f3a5f;color:#fff;padding:14px 16px;font-size:20px;font-weight:600}
.c{max-width:640px;margin:0 auto;padding:12px}
.carte{background:#fff;border-radius:12px;padding:14px;margin-bottom:14px;box-shadow:0 1px 3px #0002}
h2{margin:0 0 6px;font-size:20px}
.ok{color:#1b7a3a;font-weight:600}.ko{color:#b3261e;font-weight:600}
button{font-size:16px;padding:11px 14px;margin:4px 4px 4px 0;border:0;border-radius:8px;background:#1f3a5f;color:#fff}
button.r{background:#b3261e}button.v{background:#1b7a3a}button.g{background:#667}
input,select{font-size:16px;padding:10px;border:1px solid #bbb;border-radius:8px;width:100%;box-sizing:border-box;margin:4px 0}
.s{display:flex;align-items:center;justify-content:space-between;border-top:1px solid #eee;padding:7px 0;font-size:15px}
.s small{color:#666}.b{color:#b3261e}
#err{color:#b3261e;padding:6px 0}
.ligne{display:flex;gap:6px}.ligne>*{flex:1}
</style></head><body>
<header>Gardien Famille</header>
<div class="c" id="app"></div>
<script>
var T=sessionStorage.getItem('gt')||'';
function el(h){var d=document.createElement('div');d.innerHTML=h;return d}
async function api(chemin,corps){
  var r=await fetch(chemin,{method:'POST',headers:{'X-Token':T},body:JSON.stringify(corps)});
  var j=null;try{j=await r.json()}catch(e){}
  if(r.status==401&&chemin!='/api/login'){T='';sessionStorage.removeItem('gt');connexion();throw new Error('session')}
  if(!r.ok)throw new Error((j&&j.erreur)||'Erreur');
  return j;
}
function connexion(){
  var a=document.getElementById('app');a.innerHTML='<div class="carte"><h2>Code d\'accès</h2><input id="pin" type="password" inputmode="numeric" placeholder="Code"><button id="go">Entrer</button><div id="err"></div></div>';
  document.getElementById('go').onclick=async function(){
    try{var j=await api('/api/login',{pin:document.getElementById('pin').value});T=j.token;sessionStorage.setItem('gt',T);charger()}
    catch(e){document.getElementById('err').textContent=e.message}
  };
}
function duree(m){if(m==null)return'';if(m<60)return m+' min';return Math.floor(m/60)+' h '+('0'+(m%60)).slice(-2)}
function demande(q,def){return new Promise(function(res){
  var o=document.createElement('div');o.style.cssText='position:fixed;left:0;top:0;right:0;bottom:0;background:#0007;display:flex;align-items:center;justify-content:center;z-index:9';
  var c=document.createElement('div');c.className='carte';c.style.cssText='width:min(340px,90%);margin:0';
  var t=document.createElement('div');t.textContent=q;t.style.marginBottom='8px';
  var i=document.createElement('input');i.type='number';i.inputMode='numeric';i.value=def;
  var b1=document.createElement('button');b1.textContent='OK';
  var b2=document.createElement('button');b2.textContent='Annuler';b2.className='g';
  function fin(v){document.body.removeChild(o);res(v)}
  b1.onclick=function(){var n=parseInt(i.value,10);fin(isNaN(n)?null:n)};
  b2.onclick=function(){fin(null)};
  i.onkeydown=function(e){if(e.key=='Enter')b1.onclick()};
  c.appendChild(t);c.appendChild(i);c.appendChild(b1);c.appendChild(b2);o.appendChild(c);document.body.appendChild(o);i.focus();i.select();
})}
async function agir(o){try{await api('/api/action',o);charger()}catch(e){alert(e.message)}}
async function charger(){
  var a=document.getElementById('app');
  var e;try{e=await api('/api/action',{action:'etat'})}catch(x){return}
  a.innerHTML='<div id="err"></div>';
  e.forEach(function(p){
    var h='<div class="carte"><h2>'+p.nom+'</h2>';
    h+='<div>Internet : '+(p.coupe?'<span class="ko">COUPÉ'+(p.coupe_jusqua?' jusqu\'à '+p.coupe_jusqua:'')+'</span>':'<span class="ok">ouvert (liste autorisée)</span>')+'</div>';
    h+='<div>Session : '+(p.session?'<b>ouverte</b>':'fermée')+' · aujourd\'hui : '+duree(p.utilise)+'</div>';
    if(p.temps_actif)h+='<div>Temps restant : '+(p.raison?'<span class="ko">'+p.raison+'</span>':duree(p.restant))+'</div>';
    h+='<div style="margin-top:8px">';
    h+=p.coupe?'<button class="v" data-a="retablir">Rétablir internet</button>':'<button class="r" data-a="couper">Couper…</button>';
    h+='<button data-a="bonus">+ temps</button><button class="g" data-a="deconnecter">Fermer la session</button></div><div style="margin-top:6px"><button class="g" data-a="liste" data-g="cx">Connexions</button><button class="g" data-a="liste" data-g="hist">Recherches et visites</button><button class="g" data-a="liste" data-g="tent">Tentatives</button></div>';
    h+='<div id="cx_'+p.compte+'"></div><h3 style="margin:14px 0 4px">Sites</h3>';
    p.sites.forEach(function(s){
      h+='<div class="s"><span>'+s.domaine+' <small>'+(s.etat=='bloque'?'<span class="b">bloqué</span>':(s.jusqua?'jusqu\'au '+s.jusqua:''))+'</small></span><span>'
      +(s.etat=='bloque'?'<button class="v" data-a="debloquer" data-d="'+s.domaine+'">Débloquer</button>':'<button class="r" data-a="bloquer" data-d="'+s.domaine+'">Bloquer</button>')
      +'<button class="g" data-a="retirer" data-d="'+s.domaine+'">✕</button></span></div>';
    });
    h+='<div style="margin-top:10px"><input class="nd" placeholder="Nouveau site (ex : vikidia.org)"><div class="ligne"><input class="nm" type="number" placeholder="minutes (vide = toujours)"><button data-a="autoriser">Autoriser</button></div></div></div>';
    var d=el(h);d.dataset.c=p.compte;a.appendChild(d);
    d.querySelectorAll('button').forEach(function(b){b.onclick=function(){clic(p,b,d)}});
  });
}
function esc(t){return String(t==null?'':t).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;')}
var TITRES={cx:'Connexions (30 jours)',hist:'Recherches et visites',tent:'Tentatives réseau (7 jours)'};
async function voirListe(p,g,seul){
  var z=document.getElementById('cx_'+p.compte),r;
  try{r=await api('/api/action',{action:'liste',compte:p.compte,genre:g})}catch(e){alert(e.message);return}
  var h='<h3 style="margin:14px 0 4px">'+TITRES[g]+'</h3>';
  if(!r.length){h+='<div class="s">Rien à afficher.</div><button class="g" data-x="fermer">Fermer</button>'}
  else{
    h+='<div><button class="g" data-x="tous">Tout cocher</button><button class="r" data-x="sel">Effacer la sélection</button><button class="r" data-x="all">Tout effacer</button><button class="g" data-x="fermer">Fermer</button></div>';
    r.forEach(function(l,i){h+='<div class="s"><label style="display:flex;gap:10px;align-items:center;flex:1"><input type="checkbox" style="width:auto;margin:0" data-k="'+i+'"><span style="'+(l.rouge?'color:#b3261e':'')+'">'+esc(l.l1)+'<br><small>'+esc(l.l2)+'</small></span></label></div>'});
  }
  z.innerHTML=h;
  z.querySelectorAll('button').forEach(function(b){b.onclick=async function(){
    var x=b.dataset.x;
    if(x=='fermer'){z.innerHTML='';return}
    if(x=='tous'){z.querySelectorAll('input[type=checkbox]').forEach(function(c){c.checked=true});return}
    try{
      if(x=='sel'){
        var cles=[];z.querySelectorAll('input[type=checkbox]').forEach(function(c){if(c.checked)cles.push(r[parseInt(c.dataset.k,10)].cle)});
        if(!cles.length){alert('Coche d\'abord une ou plusieurs lignes.');return}
        if(!confirm('Effacer '+cles.length+' ligne(s) ?'))return;
        await api('/api/action',{action:'effacer',compte:p.compte,cles:cles});
      }else if(x=='all'){
        if(!confirm('Effacer TOUT cet historique ? C\'est définitif.'))return;
        await api('/api/action',{action:'toutEffacer',compte:p.compte,genre:g});
      }
      voirListe(p,g);
    }catch(e){alert(e.message)}
  }});
}
async function clic(p,b,d){
  var act=b.dataset.a,o={action:act,compte:p.compte};
  if(act=='couper'){var m=await demande('Couper combien de minutes ? (0 = jusqu\'à rétablissement)','60');if(m===null)return;o.minutes=m}
  else if(act=='bonus'){var m2=await demande('Minutes à ajouter aujourd\'hui ?','15');if(m2===null)return;o.minutes=m2}
  else if(act=='deconnecter'){if(!confirm('Fermer la session de '+p.nom+' ?'))return}
  else if(act=='bloquer'){o.domaine=b.dataset.d;var m3=await demande('Bloquer combien de minutes ? (0 = jusqu\'à nouvel ordre)','0');if(m3===null)return;o.minutes=m3}
  else if(act=='debloquer'){o.domaine=b.dataset.d}
  else if(act=='retirer'){if(!confirm('Retirer '+b.dataset.d+' ?'))return;o.domaine=b.dataset.d}
  else if(act=='autoriser'){o.domaine=d.querySelector('.nd').value;var v=d.querySelector('.nm').value;o.minutes=v?parseInt(v,10):0}
  else if(act=='liste'){await voirListe(p,b.dataset.g);return}
  agir(o);
}
if(T)charger();else connexion();
setInterval(function(){if(T&&!document.hidden&&!document.querySelector('[data-x]'))charger()},60000);
</script></body></html>
'@

# ================== INTERFACE ==================
function Pt($x, $y) { New-Object Drawing.Point($x, $y) }
function Sz($w, $h) { New-Object Drawing.Size($w, $h) }

function Sur-Erreur($e) {
    [void][Windows.Forms.MessageBox]::Show(("Erreur : " + $e.Exception.Message), 'Gardien Famille', 'OK', 'Error')
}

function Nouvelle-Grille($colonnes, [bool]$multi = $false) {
    $g = New-Object Windows.Forms.DataGridView
    $g.Dock = 'Fill'
    $g.ReadOnly = $true
    $g.AllowUserToAddRows = $false
    $g.AllowUserToDeleteRows = $false
    $g.RowHeadersVisible = $false
    $g.SelectionMode = 'FullRowSelect'
    $g.MultiSelect = $multi
    $g.AutoSizeColumnsMode = 'Fill'
    $g.BackgroundColor = [Drawing.Color]::White
    foreach ($col in $colonnes) { [void]$g.Columns.Add($col, $col) }
    return $g
}

function Nouveau-Bouton([string]$texte, [int]$x, [int]$largeur) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $texte
    $b.Location = Pt $x 8
    $b.Size = Sz $largeur 30
    return $b
}

function Dialogue-Site([string]$titre, [string]$domaineFixe, [string]$libelleDuree, [bool]$sansDomaine = $false, [string]$libelleSans = 'Pour toujours') {
    $f = New-Object Windows.Forms.Form
    $f.Text = $titre
    $f.StartPosition = 'CenterParent'
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false

    $y = 15
    $t = $null
    if (-not $sansDomaine) {
        $l1 = New-Object Windows.Forms.Label
        $l1.Text = 'Site (exemple : vikidia.org)'; $l1.Location = Pt 15 $y; $l1.AutoSize = $true
        $y += 23
        $t = New-Object Windows.Forms.TextBox
        $t.Location = Pt 15 $y; $t.Size = Sz 380 24
        if ($domaineFixe) { $t.Text = $domaineFixe; $t.ReadOnly = $true }
        $y += 42
        $f.Controls.AddRange(@($l1, $t))
    }

    $chk = New-Object Windows.Forms.CheckBox
    $chk.Text = $libelleSans; $chk.Checked = $true; $chk.Location = Pt 15 $y; $chk.AutoSize = $true
    $y += 32

    $l2 = New-Object Windows.Forms.Label
    $l2.Text = $libelleDuree + ' (durée précise)'; $l2.Location = Pt 15 $y; $l2.AutoSize = $true
    $y += 23
    $num = New-Object Windows.Forms.NumericUpDown
    $num.Minimum = 1; $num.Maximum = 9999; $num.Value = 30
    $num.Location = Pt 15 $y; $num.Size = Sz 90 24; $num.Enabled = $false
    $unite = New-Object Windows.Forms.ComboBox
    $unite.DropDownStyle = 'DropDownList'
    [void]$unite.Items.Add('minutes'); [void]$unite.Items.Add('heures'); [void]$unite.Items.Add('jours')
    $unite.SelectedIndex = 0
    $unite.Location = Pt 115 $y; $unite.Size = Sz 110 24; $unite.Enabled = $false
    $y += 50

    $chk.Add_CheckedChanged({ $num.Enabled = (-not $chk.Checked); $unite.Enabled = (-not $chk.Checked) }.GetNewClosure())

    $ok = New-Object Windows.Forms.Button
    $ok.Text = 'Valider'; $ok.Location = Pt 215 $y; $ok.Size = Sz 90 30; $ok.DialogResult = 'OK'
    $an = New-Object Windows.Forms.Button
    $an.Text = 'Annuler'; $an.Location = Pt 310 $y; $an.Size = Sz 90 30; $an.DialogResult = 'Cancel'
    $f.AcceptButton = $ok; $f.CancelButton = $an
    $f.Controls.AddRange(@($chk, $l2, $num, $unite, $ok, $an))
    $f.ClientSize = Sz 415 ($y + 50)

    if ($f.ShowDialog() -ne 'OK') { return $null }

    $d = $null
    if (-not $sansDomaine) {
        $d = Normaliser-Domaine $t.Text
        if (-not $d) { [void][Windows.Forms.MessageBox]::Show('Adresse de site non valide.', 'Gardien Famille'); return $null }
    }
    $min = 0
    if (-not $chk.Checked) {
        $mult = 1
        if ($unite.SelectedIndex -eq 1) { $mult = 60 }
        if ($unite.SelectedIndex -eq 2) { $mult = 1440 }
        $min = [int]$num.Value * $mult
    }
    return [pscustomobject]@{ Domaine = $d; Minutes = $min }
}

function Dialogue-Nombre([string]$titre, [string]$libelle, [int]$defaut, [int]$mini, [int]$maxi) {
    $f = New-Object Windows.Forms.Form
    $f.Text = $titre
    $f.StartPosition = 'CenterParent'
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $f.ClientSize = Sz 360 120
    $l = New-Object Windows.Forms.Label
    $l.Text = $libelle; $l.Location = Pt 15 15; $l.AutoSize = $true
    $n = New-Object Windows.Forms.NumericUpDown
    $n.Minimum = $mini; $n.Maximum = $maxi; $n.Value = $defaut
    $n.Location = Pt 15 42; $n.Size = Sz 110 24
    $ok = New-Object Windows.Forms.Button
    $ok.Text = 'Valider'; $ok.Location = Pt 160 75; $ok.Size = Sz 90 30; $ok.DialogResult = 'OK'
    $an = New-Object Windows.Forms.Button
    $an.Text = 'Annuler'; $an.Location = Pt 255 75; $an.Size = Sz 90 30; $an.DialogResult = 'Cancel'
    $f.AcceptButton = $ok; $f.CancelButton = $an
    $f.Controls.AddRange(@($l, $n, $ok, $an))
    if ($f.ShowDialog() -ne 'OK') { return $null }
    return [int]$n.Value
}

function Dialogue-NouveauProfil {
    $comptes = @(Lister-Comptes)
    $f = New-Object Windows.Forms.Form
    $f.Text = 'Nouveau profil'
    $f.StartPosition = 'CenterParent'
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $f.ClientSize = Sz 470 270

    $l1 = New-Object Windows.Forms.Label
    $l1.Text = "Prénom de l'enfant :"; $l1.Location = Pt 15 15; $l1.AutoSize = $true
    $t = New-Object Windows.Forms.TextBox
    $t.Location = Pt 15 38; $t.Size = Sz 430 24
    $l2 = New-Object Windows.Forms.Label
    $l2.Text = "Compte Windows de l'enfant :"; $l2.Location = Pt 15 75; $l2.AutoSize = $true
    $cb = New-Object Windows.Forms.ComboBox
    $cb.DropDownStyle = 'DropDownList'
    foreach ($c in $comptes) { [void]$cb.Items.Add($c) }
    if ($cb.Items.Count -gt 0) { $cb.SelectedIndex = 0 }
    $cb.Location = Pt 15 98; $cb.Size = Sz 250 24
    $note = New-Object Windows.Forms.Label
    $note.Location = Pt 15 135; $note.Size = Sz 440 80
    $note.Text = "Le compte Windows doit déjà exister, en compte STANDARD (pas administrateur) : Paramètres, Comptes, Famille, Ajouter un compte. Il apparaît ici dès qu'il s'est connecté une première fois."
    $ok = New-Object Windows.Forms.Button
    $ok.Text = 'Créer le profil'; $ok.Location = Pt 255 225; $ok.Size = Sz 110 30; $ok.DialogResult = 'OK'
    $an = New-Object Windows.Forms.Button
    $an.Text = 'Annuler'; $an.Location = Pt 370 225; $an.Size = Sz 90 30; $an.DialogResult = 'Cancel'
    $f.AcceptButton = $ok; $f.CancelButton = $an
    $f.Controls.AddRange(@($l1, $t, $l2, $cb, $note, $ok, $an))

    if ($f.ShowDialog() -ne 'OK') { return $null }
    $nom = $t.Text.Trim()
    if (-not $nom) { [void][Windows.Forms.MessageBox]::Show('Écris le prénom de l''enfant.', 'Gardien Famille'); return $null }
    if ($cb.SelectedIndex -lt 0) { [void][Windows.Forms.MessageBox]::Show('Aucun compte Windows disponible. Crée-le d''abord dans Windows.', 'Gardien Famille'); return $null }
    return [pscustomobject]@{ Nom = $nom; Compte = [string]$cb.SelectedItem }
}

# ---------- acces au profil courant ----------
function Profil-Courant {
    $c = Lire-Config
    foreach ($p in $c.profils) { if ($p.compte -ieq $script:Compte) { return $p } }
    return $null
}

function Modifier-Profil([scriptblock]$bloc) {
    $c = Lire-Config
    foreach ($p in $c.profils) {
        if ($p.compte -ieq $script:Compte) { & $bloc $p; break }
    }
    Sauver-Config $c
}

function Remplir-Profils([string]$selection) {
    $c = Lire-Config
    $script:Maj = $true
    $script:cbProfil.Items.Clear()
    $script:ListeComptes = @()
    $idx = 0; $i = 0
    foreach ($p in $c.profils) {
        [void]$script:cbProfil.Items.Add($p.nom + '   (compte : ' + $p.compte + ')')
        $script:ListeComptes += $p.compte
        if ($selection -and ($p.compte -ieq $selection)) { $idx = $i }
        $i++
    }
    if ($script:cbProfil.Items.Count -gt 0) {
        $script:cbProfil.SelectedIndex = $idx
        $script:Compte = $script:ListeComptes[$idx]
    } else { $script:Compte = $null }
    $script:Maj = $false
}

function Appliquer-Et-Rafraichir {
    try { [void](Appliquer $true) } catch { Sur-Erreur $_ }
    Remplir-Sites
    Maj-Internet
    Remplir-Resume
}

# ---------- onglet Resume ----------
function Texte-Resume {
    $p = Profil-Courant
    if (-not $p) { return "Aucun profil. Clique sur « Nouveau profil »." }
    $now = Get-Date
    $l = @()
    $l += ("Profil : " + $p.nom + "   (compte Windows : " + $p.compte + ")")
    $l += ""
    $actifs = @($p.sites | Where-Object { Site-Actif $_ $now }).Count
    $l += ("Sites autorisés en ce moment : " + $actifs + " sur " + @($p.sites).Count)
    if ($p.coupure_active) {
        $j = Depuis-Texte $p.coupure_jusqua
        if ($j) { $l += ("Internet : COUPÉ jusqu'à " + $j.ToString('HH:mm (dd/MM)', $Fr)) } else { $l += "Internet : COUPÉ (jusqu'à rétablissement)" }
    } else { $l += "Internet : ouvert (limité à la liste des sites autorisés)" }
    $l += ""
    if (Session-Active $p.compte) { $l += "Session : OUVERTE en ce moment" } else { $l += "Session : fermée" }
    $u = Temps-Utilise $p.compte
    $l += ("Temps d'écran aujourd'hui : " + (Format-Duree $u))
    if ($p.temps_actif) {
        $a = Autorisation-Temps $p $now
        if ($a.Ok) { $l += ("Temps restant aujourd'hui : " + (Format-Duree $a.Restant)) }
        else { $l += ("Accès fermé en ce moment : " + $a.Raison) }
        $l += ("Plage autorisée : " + $p.heure_debut + " - " + $p.heure_fin)
    } else { $l += "Limite de temps : désactivée" }
    return ($l -join "`r`n")
}

function Remplir-Resume { $script:txtResume.Text = Texte-Resume }

# ---------- onglet Sites ----------
function Remplir-Sites {
    $g = $script:gSites
    $g.Rows.Clear()
    $p = Profil-Courant
    if (-not $p) { return }
    $now = Get-Date
    foreach ($s in ($p.sites | Sort-Object domaine)) {
        $e = Depuis-Texte $s.expire
        $pa = Depuis-Texte $s.pause
        $etat = 'Autorisé'
        if ($pa -and $pa -gt $now) { $etat = 'BLOQUÉ' }
        $txtE = 'Pour toujours'
        if ($e) { $txtE = $e.ToString('dd/MM/yyyy HH:mm', $Fr) }
        $txtP = ''
        if ($pa -and $pa -gt $now) {
            if ($pa.Year -ge 9000) { $txtP = "Jusqu'à nouvel ordre" } else { $txtP = $pa.ToString('dd/MM/yyyy HH:mm', $Fr) }
        }
        $i = $g.Rows.Add($s.domaine, $etat, $txtE, $txtP)
        if ($etat -eq 'BLOQUÉ') { $g.Rows[$i].DefaultCellStyle.BackColor = [Drawing.Color]::MistyRose }
    }
}

function Site-Selectionne {
    $g = $script:gSites
    if ($g.SelectedRows.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show("Sélectionne d'abord un site dans la liste.", 'Gardien Famille'); return $null }
    return [string]$g.SelectedRows[0].Cells[0].Value
}

# ---------- onglet Internet ----------
function Maj-Internet {
    $p = Profil-Courant
    if (-not $p) { $script:lblNet.Text = ''; return }
    if ($p.coupure_active) {
        $j = Depuis-Texte $p.coupure_jusqua
        if ($j) { $script:lblNet.Text = ("Internet de " + $p.nom + " : COUPÉ jusqu'à " + $j.ToString('HH:mm (dd/MM)', $Fr)) }
        else { $script:lblNet.Text = ("Internet de " + $p.nom + " : COUPÉ (jusqu'à ce que tu le rétablisses)") }
        $script:lblNet.ForeColor = [Drawing.Color]::Firebrick
    } else {
        $script:lblNet.Text = ("Internet de " + $p.nom + " : ouvert (limité à la liste des sites autorisés)")
        $script:lblNet.ForeColor = [Drawing.Color]::DarkGreen
    }
}

function Couper-Internet([int]$minutes) {
    Modifier-Profil {
        param($p)
        $p.coupure_active = $true
        if ($minutes -gt 0) { $p.coupure_jusqua = Vers-Texte ((Get-Date).AddMinutes($minutes)) } else { $p.coupure_jusqua = $null }
    }
    Ecrire-Journal ($script:NomCourant + " : internet COUPE (" + (Texte-Duree $minutes) + ")")
    Appliquer-Et-Rafraichir
}

# ---------- onglet Temps d'ecran ----------
function Charger-Temps {
    $p = Profil-Courant
    if (-not $p) { return }
    $script:Maj = $true
    $script:chkTps.Checked = [bool]$p.temps_actif
    $script:numSem.Value = [int]$p.min_semaine
    $script:numWe.Value = [int]$p.min_weekend
    $script:dtDeb.Value = [datetime]::ParseExact([string]$p.heure_debut, 'HH:mm', $Inv)
    $script:dtFin.Value = [datetime]::ParseExact([string]$p.heure_fin, 'HH:mm', $Inv)
    $script:Maj = $false
    $bonus = ''
    if ($p.bonus_date -eq (Get-Date).ToString('yyyy-MM-dd', $Inv)) { $bonus = ("Temps en plus accordé aujourd'hui : " + $p.bonus_min + " min") }
    $script:lblBonus.Text = $bonus
}

# ---------- onglet Connexions ----------
function Remplir-Connexions {
    $g = $script:gCx
    $g.Rows.Clear()
    $p = Profil-Courant
    if (-not $p) { return }
    $jours = [int](($script:cbCx.SelectedItem -as [string]) -replace '\D', '')
    $lignes = @(Lignes-Historique $p 'cx' $jours)
    $total = 0.0
    foreach ($l in $lignes) {
        $i = $g.Rows.Add($l.Jour, $l.Debut, $l.Fin, $l.Duree)
        $g.Rows[$i].Tag = $l.Cle
        $total += $l.Minutes
    }
    $script:lblCx.Text = 'Total sur la période : ' + (Format-Duree ([TimeSpan]::FromMinutes($total))) + '   (' + $lignes.Count + ' connexion(s))'
}

# ---------- onglet Recherches ----------
function Remplir-Historique {
    $g = $script:gHist
    $g.Rows.Clear()
    $p = Profil-Courant
    if (-not $p) { return }
    $lignes = @(Lignes-Historique $p 'hist' 7 ([bool]$script:chkHors.Checked))
    foreach ($l in $lignes) {
        $i = $g.Rows.Add($l.Date.ToString('dd/MM/yyyy HH:mm', $Fr), $l.Type, $l.Contenu, $l.Statut)
        $g.Rows[$i].Tag = $l.Cle
        if ($l.Rouge) { $g.Rows[$i].DefaultCellStyle.BackColor = [Drawing.Color]::MistyRose }
    }
    $script:lblHist.Text = ([string]$lignes.Count) + " ligne(s). Les lignes roses sont des sites hors de la liste autorisée."
}

# ---------- onglet Tentatives ----------
function Remplir-Tentatives {
    $g = $script:gTent
    $g.Rows.Clear()
    $p = Profil-Courant
    if (-not $p) { return }
    $lignes = @(Lignes-Historique $p 'tent' 7)
    foreach ($l in $lignes) {
        $i = $g.Rows.Add($l.Domaine, $l.N, $l.Date.ToString('dd/MM/yyyy HH:mm', $Fr))
        $g.Rows[$i].Tag = $l.Cle
    }
    $script:lblTent.Text = $lignes.Count.ToString() + ' nom(s) de sites demandés pendant ses sessions (7 derniers jours), hors liste autorisée.'
}

function Rafraichir-Genre([string]$genre) {
    switch ($genre) { 'cx' { Remplir-Connexions } 'hist' { Remplir-Historique } 'tent' { Remplir-Tentatives } }
}

function Effacer-Selection($grille, [string]$genre) {
    $cles = @()
    foreach ($r in $grille.SelectedRows) { if ($r.Tag) { $cles += [string]$r.Tag } }
    if ($cles.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show("Sélectionne d'abord une ou plusieurs lignes (Ctrl ou Maj + clic pour en choisir plusieurs).", 'Gardien Famille'); return }
    $rep = [Windows.Forms.MessageBox]::Show("Effacer " + $cles.Count + " ligne(s) de la liste ?", 'Gardien Famille', 'YesNo', 'Question')
    if ($rep -ne 'Yes') { return }
    Masquer-Lignes $script:Compte $cles
    Ecrire-Journal ($script:NomCourant + " : " + $cles.Count + " ligne(s) d'historique effacée(s) (" + $genre + ")")
    Rafraichir-Genre $genre
}

function Tout-Effacer-Genre([string]$genre) {
    $rep = [Windows.Forms.MessageBox]::Show("Effacer TOUT cet historique dans Gardien ? Cette action est définitive.", 'Gardien Famille', 'YesNo', 'Warning')
    if ($rep -ne 'Yes') { return }
    Tout-Masquer $script:Compte $genre
    Ecrire-Journal ($script:NomCourant + " : historique entièrement effacé (" + $genre + ")")
    Rafraichir-Genre $genre
}

function Texte-Diagnostic {
    $l = @()
    $t = Get-ScheduledTask -TaskName $NomTache -ErrorAction SilentlyContinue
    if ($t) { $l += ("Tâche automatique : présente (" + $t.State + ")") } else { $l += "Tâche automatique : ABSENTE" }
    try {
        $j = Get-WinEvent -ListLog 'Microsoft-Windows-DNS-Client/Operational'
        $l += ("Journal DNS : activé = " + $j.IsEnabled)
    } catch { $l += "Journal DNS : indisponible" }
    $l += ("Version de l'application : " + $Version)
    $l += ("Dossier de données : " + $Dossier)
    $c = Lire-Config
    foreach ($p in $c.profils) {
        $l += ""
        $l += ("--- " + $p.nom + " (" + $p.compte + ") ---")
        $pw = Trouver-ProfilWin $p.compte
        if (-not $pw) { $l += "Compte Windows : INTROUVABLE"; continue }
        if (Compte-EstAdmin $p.compte) { $l += "ATTENTION : ce compte est ADMINISTRATEUR, l'enfant peut contourner les protections." }
        $r = Get-NetFirewallRule -DisplayName ($NomRegleBase + $p.compte) -ErrorAction SilentlyContinue
        if ($r) { $l += "Coupure internet : ACTIVE" } else { $l += "Coupure internet : inactive" }
        try {
            $script:nbPol = 0
            Avec-Profil $pw { param($racine)
                $k = "$racine\Software\Policies\Microsoft\Edge\URLAllowlist"
                if (Test-Path $k) { $script:nbPol = (Get-Item $k).ValueCount }
            }
            $l += ("Règles Edge appliquées : " + $script:nbPol + " site(s) autorisé(s)")
        } catch { $l += ("Règles Edge : " + $_.Exception.Message) }
    }
    return ($l -join "`r`n")
}

function Lancer-Gui {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $script:Maj = $false
    $script:Compte = $null

    $f = New-Object Windows.Forms.Form
    $f.Text = 'Gardien Famille  -  version ' + $Version
    $f.Size = Sz 1000 680
    $f.StartPosition = 'CenterScreen'

    # ---- bandeau profil ----
    $haut = New-Object Windows.Forms.Panel
    $haut.Dock = 'Top'; $haut.Height = 52
    $lp = New-Object Windows.Forms.Label
    $lp.Text = 'Profil :'; $lp.Location = Pt 10 17; $lp.AutoSize = $true
    $script:cbProfil = New-Object Windows.Forms.ComboBox
    $script:cbProfil.DropDownStyle = 'DropDownList'
    $script:cbProfil.Location = Pt 62 13; $script:cbProfil.Size = Sz 300 24
    $bNew = New-Object Windows.Forms.Button
    $bNew.Text = 'Nouveau profil…'; $bNew.Location = Pt 375 10; $bNew.Size = Sz 140 30
    $bDel = New-Object Windows.Forms.Button
    $bDel.Text = 'Supprimer ce profil'; $bDel.Location = Pt 523 10; $bDel.Size = Sz 150 30
    $haut.Controls.AddRange(@($lp, $script:cbProfil, $bNew, $bDel))

    $tabs = New-Object Windows.Forms.TabControl
    $tabs.Dock = 'Fill'

    # ---- Onglet Resume ----
    $p0 = New-Object Windows.Forms.TabPage; $p0.Text = 'Résumé'
    $script:txtResume = New-Object Windows.Forms.TextBox
    $script:txtResume.Multiline = $true; $script:txtResume.ReadOnly = $true; $script:txtResume.Dock = 'Fill'
    $script:txtResume.Font = New-Object Drawing.Font('Segoe UI', 12)
    $bar0 = New-Object Windows.Forms.Panel; $bar0.Dock = 'Top'; $bar0.Height = 46
    $bR = Nouveau-Bouton 'Actualiser' 8 110
    $bar0.Controls.Add($bR)
    $p0.Controls.Add($script:txtResume); $p0.Controls.Add($bar0)
    $bR.Add_Click({ try { Remplir-Resume } catch { Sur-Erreur $_ } })

    # ---- Onglet Sites ----
    $p1 = New-Object Windows.Forms.TabPage; $p1.Text = 'Sites autorisés'
    $script:gSites = Nouvelle-Grille @('Site', 'État', "Autorisé jusqu'au", "Bloqué jusqu'au")
    $bar1 = New-Object Windows.Forms.Panel; $bar1.Dock = 'Top'; $bar1.Height = 46
    $bAj = Nouveau-Bouton 'Ajouter un site' 8 130
    $bRe = Nouveau-Bouton 'Retirer' 146 90
    $bBl = Nouveau-Bouton 'Bloquer…' 244 100
    $bDe = Nouveau-Bouton 'Débloquer' 352 100
    $bAp = Nouveau-Bouton 'Appliquer maintenant' 460 170
    $bar1.Controls.AddRange(@($bAj, $bRe, $bBl, $bDe, $bAp))
    $p1.Controls.Add($script:gSites); $p1.Controls.Add($bar1)

    $bAj.Add_Click({ try {
        $r = Dialogue-Site 'Autoriser un site' '' 'Autorisé pendant'
        if ($r) {
            $exp = $null
            if ($r.Minutes -gt 0) { $exp = Vers-Texte ((Get-Date).AddMinutes($r.Minutes)) }
            Modifier-Profil {
                param($p)
                $p.sites = @($p.sites | Where-Object { $_.domaine -ne $r.Domaine })
                $p.sites += [pscustomobject]@{ domaine = $r.Domaine; expire = $exp; pause = $null }
            }
            Ecrire-Journal ($script:NomCourant + " : site autorisé : " + $r.Domaine + " (" + (Texte-Duree $r.Minutes) + ")")
            Appliquer-Et-Rafraichir
        }
    } catch { Sur-Erreur $_ } })

    $bRe.Add_Click({ try {
        $d = Site-Selectionne
        if ($d) {
            $rep = [Windows.Forms.MessageBox]::Show("Retirer $d de la liste ?", 'Gardien Famille', 'YesNo', 'Question')
            if ($rep -eq 'Yes') {
                Modifier-Profil {
                    param($p)
                    $p.sites = @($p.sites | Where-Object { $_.domaine -ne $d })
                }
                Ecrire-Journal ($script:NomCourant + " : site retiré : " + $d)
                Appliquer-Et-Rafraichir
            }
        }
    } catch { Sur-Erreur $_ } })

    $bBl.Add_Click({ try {
        $d = Site-Selectionne
        if ($d) {
            $r = Dialogue-Site 'Bloquer un site' $d 'Bloqué pendant' $false "Jusqu'à nouvel ordre"
            if ($r) {
                $fin = '9999-12-31 00:00:00'
                if ($r.Minutes -gt 0) { $fin = Vers-Texte ((Get-Date).AddMinutes($r.Minutes)) }
                Modifier-Profil {
                    param($p)
                    foreach ($s in $p.sites) { if ($s.domaine -eq $d) { $s.pause = $fin } }
                }
                Ecrire-Journal ($script:NomCourant + " : site bloqué : " + $d + " (" + (Texte-Duree $r.Minutes) + ")")
                Appliquer-Et-Rafraichir
            }
        }
    } catch { Sur-Erreur $_ } })

    $bDe.Add_Click({ try {
        $d = Site-Selectionne
        if ($d) {
            Modifier-Profil {
                param($p)
                foreach ($s in $p.sites) { if ($s.domaine -eq $d) { $s.pause = $null } }
            }
            Ecrire-Journal ($script:NomCourant + " : site débloqué : " + $d)
            Appliquer-Et-Rafraichir
        }
    } catch { Sur-Erreur $_ } })

    $bAp.Add_Click({ Appliquer-Et-Rafraichir })

    # ---- Onglet Internet ----
    $p2 = New-Object Windows.Forms.TabPage; $p2.Text = 'Internet'
    $script:lblNet = New-Object Windows.Forms.Label
    $script:lblNet.Location = Pt 20 20; $script:lblNet.AutoSize = $true
    $script:lblNet.Font = New-Object Drawing.Font('Segoe UI', 13, [Drawing.FontStyle]::Bold)
    $b1 = New-Object Windows.Forms.Button; $b1.Text = "Couper maintenant (jusqu'à rétablissement)"; $b1.Location = Pt 20 80; $b1.Size = Sz 330 40
    $b2 = New-Object Windows.Forms.Button; $b2.Text = 'Couper 1 heure'; $b2.Location = Pt 20 130; $b2.Size = Sz 160 40
    $b3 = New-Object Windows.Forms.Button; $b3.Text = 'Couper 2 heures'; $b3.Location = Pt 190 130; $b3.Size = Sz 160 40
    $b5 = New-Object Windows.Forms.Button; $b5.Text = 'Couper pendant une durée précise…'; $b5.Location = Pt 20 180; $b5.Size = Sz 330 40
    $b4 = New-Object Windows.Forms.Button; $b4.Text = 'Rétablir internet'; $b4.Location = Pt 20 230; $b4.Size = Sz 330 40
    $note = New-Object Windows.Forms.Label
    $note.Location = Pt 20 295; $note.Size = Sz 900 120
    $note.Text = "La coupure ne concerne que la session de l'enfant choisi : ton compte n'est pas touché.`r`nLe réseau de la maison (Freebox, disque) reste accessible pour l'Explorateur.`r`nPour couper à distance depuis ton téléphone : application Freebox, contrôle parental, mettre l'appareil en pause."
    $p2.Controls.AddRange(@($script:lblNet, $b1, $b2, $b3, $b5, $b4, $note))
    $b1.Add_Click({ try { Couper-Internet 0 } catch { Sur-Erreur $_ } })
    $b2.Add_Click({ try { Couper-Internet 60 } catch { Sur-Erreur $_ } })
    $b3.Add_Click({ try { Couper-Internet 120 } catch { Sur-Erreur $_ } })
    $b5.Add_Click({ try {
        $r = Dialogue-Site 'Couper internet' '' 'Coupé pendant' $true "Jusqu'à ce que je le rétablisse"
        if ($r) { Couper-Internet $r.Minutes }
    } catch { Sur-Erreur $_ } })
    $b4.Add_Click({ try {
        Modifier-Profil { param($p) $p.coupure_active = $false; $p.coupure_jusqua = $null }
        Ecrire-Journal ($script:NomCourant + " : internet RETABLI.")
        Appliquer-Et-Rafraichir
    } catch { Sur-Erreur $_ } })

    # ---- Onglet Temps d'ecran ----
    $p3 = New-Object Windows.Forms.TabPage; $p3.Text = "Temps d'écran"
    $script:chkTps = New-Object Windows.Forms.CheckBox
    $script:chkTps.Text = "Activer la limite de temps pour ce profil"; $script:chkTps.Location = Pt 20 20; $script:chkTps.AutoSize = $true
    $l31 = New-Object Windows.Forms.Label; $l31.Text = 'Durée max. par jour de semaine (minutes) :'; $l31.Location = Pt 20 65; $l31.AutoSize = $true
    $script:numSem = New-Object Windows.Forms.NumericUpDown; $script:numSem.Minimum = 0; $script:numSem.Maximum = 1440; $script:numSem.Location = Pt 330 62; $script:numSem.Size = Sz 90 24
    $l32 = New-Object Windows.Forms.Label; $l32.Text = 'Durée max. par jour de week-end (minutes) :'; $l32.Location = Pt 20 105; $l32.AutoSize = $true
    $script:numWe = New-Object Windows.Forms.NumericUpDown; $script:numWe.Minimum = 0; $script:numWe.Maximum = 1440; $script:numWe.Location = Pt 330 102; $script:numWe.Size = Sz 90 24
    $l33 = New-Object Windows.Forms.Label; $l33.Text = 'Autorisé de :'; $l33.Location = Pt 20 145; $l33.AutoSize = $true
    $script:dtDeb = New-Object Windows.Forms.DateTimePicker; $script:dtDeb.Format = 'Time'; $script:dtDeb.ShowUpDown = $true; $script:dtDeb.Location = Pt 120 142; $script:dtDeb.Size = Sz 90 24
    $l34 = New-Object Windows.Forms.Label; $l34.Text = 'à :'; $l34.Location = Pt 225 145; $l34.AutoSize = $true
    $script:dtFin = New-Object Windows.Forms.DateTimePicker; $script:dtFin.Format = 'Time'; $script:dtFin.ShowUpDown = $true; $script:dtFin.Location = Pt 255 142; $script:dtFin.Size = Sz 90 24
    $bTs = New-Object Windows.Forms.Button; $bTs.Text = 'Enregistrer'; $bTs.Location = Pt 20 190; $bTs.Size = Sz 150 36
    $bTb = New-Object Windows.Forms.Button; $bTb.Text = "Donner du temps en plus aujourd'hui…"; $bTb.Location = Pt 180 190; $bTb.Size = Sz 280 36
    $bTd = New-Object Windows.Forms.Button; $bTd.Text = 'Déconnecter maintenant'; $bTd.Location = Pt 20 240; $bTd.Size = Sz 240 36
    $script:lblBonus = New-Object Windows.Forms.Label; $script:lblBonus.Location = Pt 20 290; $script:lblBonus.AutoSize = $true
    $note3 = New-Object Windows.Forms.Label
    $note3.Location = Pt 20 330; $note3.Size = Sz 900 110
    $note3.Text = "Quand la limite ou la plage horaire est dépassée, la session de l'enfant se ferme automatiquement.`r`nUn message l'avertit 5 minutes avant, puis 1 minute avant.`r`nNe double pas ce réglage avec le temps d'écran de Microsoft Family Safety : garde l'un ou l'autre."
    $p3.Controls.AddRange(@($script:chkTps, $l31, $script:numSem, $l32, $script:numWe, $l33, $script:dtDeb, $l34, $script:dtFin, $bTs, $bTb, $bTd, $script:lblBonus, $note3))

    $bTs.Add_Click({ try {
        $a = [bool]$script:chkTps.Checked; $s = [int]$script:numSem.Value; $w = [int]$script:numWe.Value
        $d1 = $script:dtDeb.Value.ToString('HH:mm', $Inv); $d2 = $script:dtFin.Value.ToString('HH:mm', $Inv)
        Modifier-Profil {
            param($p)
            $p.temps_actif = $a; $p.min_semaine = $s; $p.min_weekend = $w; $p.heure_debut = $d1; $p.heure_fin = $d2
        }
        Ecrire-Journal ($script:NomCourant + " : temps d'écran modifié (actif : " + $a + ", semaine : " + $s + " min, week-end : " + $w + " min, " + $d1 + "-" + $d2 + ")")
        [void][Windows.Forms.MessageBox]::Show('Réglages enregistrés.', 'Gardien Famille')
        Remplir-Resume
    } catch { Sur-Erreur $_ } })

    $bTb.Add_Click({ try {
        $n = Dialogue-Nombre "Temps en plus" "Minutes à ajouter pour aujourd'hui :" 15 1 600
        if ($n) {
            $auj = (Get-Date).ToString('yyyy-MM-dd', $Inv)
            Modifier-Profil {
                param($p)
                if ($p.bonus_date -eq $auj) { $p.bonus_min = [int]$p.bonus_min + $n } else { $p.bonus_date = $auj; $p.bonus_min = $n }
            }
            Ecrire-Journal ($script:NomCourant + " : +" + $n + " min accordées aujourd'hui")
            Charger-Temps; Remplir-Resume
        }
    } catch { Sur-Erreur $_ } })

    $bTd.Add_Click({ try {
        $rep = [Windows.Forms.MessageBox]::Show("Fermer la session de " + $script:NomCourant + " maintenant ?", 'Gardien Famille', 'YesNo', 'Question')
        if ($rep -eq 'Yes') {
            $n = Deconnecter-Utilisateur $script:Compte "Papa ferme la session. Enregistre ton travail."
            Ecrire-Journal ($script:NomCourant + " : session fermée par le parent.")
            if ($n -eq 0) { [void][Windows.Forms.MessageBox]::Show("Aucune session ouverte pour ce compte.", 'Gardien Famille') }
            Remplir-Resume
        }
    } catch { Sur-Erreur $_ } })

    # ---- Onglet Connexions ----
    $p4 = New-Object Windows.Forms.TabPage; $p4.Text = 'Connexions'
    $script:gCx = Nouvelle-Grille @('Jour', 'Début', 'Fin', 'Durée') $true
    $bar4 = New-Object Windows.Forms.Panel; $bar4.Dock = 'Top'; $bar4.Height = 46
    $script:cbCx = New-Object Windows.Forms.ComboBox
    $script:cbCx.DropDownStyle = 'DropDownList'; $script:cbCx.Location = Pt 8 11; $script:cbCx.Size = Sz 110 24
    [void]$script:cbCx.Items.Add('7 jours'); [void]$script:cbCx.Items.Add('30 jours'); $script:cbCx.SelectedIndex = 0
    $bCx = Nouveau-Bouton 'Actualiser' 128 100
    $script:lblCx = New-Object Windows.Forms.Label; $script:lblCx.Location = Pt 600 15; $script:lblCx.AutoSize = $true
    $bCxE = Nouveau-Bouton 'Effacer la sélection' 238 160
    $bCxT = Nouveau-Bouton 'Tout effacer' 404 110
    $bar4.Controls.AddRange(@($script:cbCx, $bCx, $bCxE, $bCxT, $script:lblCx))
    $bCxE.Add_Click({ try { Effacer-Selection $script:gCx 'cx' } catch { Sur-Erreur $_ } })
    $bCxT.Add_Click({ try { Tout-Effacer-Genre 'cx' } catch { Sur-Erreur $_ } })
    $p4.Controls.Add($script:gCx); $p4.Controls.Add($bar4)
    $bCx.Add_Click({ try { Remplir-Connexions } catch { Sur-Erreur $_ } })
    $script:cbCx.Add_SelectedIndexChanged({ try { Remplir-Connexions } catch { Sur-Erreur $_ } })

    # ---- Onglet Recherches et visites ----
    $p5 = New-Object Windows.Forms.TabPage; $p5.Text = 'Recherches et visites'
    $script:gHist = Nouvelle-Grille @('Date', 'Type', 'Contenu', 'Statut') $true
    $bar5 = New-Object Windows.Forms.Panel; $bar5.Dock = 'Top'; $bar5.Height = 46
    $bH = Nouveau-Bouton 'Actualiser' 8 100
    $script:chkHors = New-Object Windows.Forms.CheckBox
    $script:chkHors.Text = 'Seulement recherches et sites hors liste'; $script:chkHors.Location = Pt 120 14; $script:chkHors.AutoSize = $true
    $script:chkHors.Location = Pt 120 14
    $bHE = Nouveau-Bouton 'Effacer la sélection' 400 160
    $bHT = Nouveau-Bouton 'Tout effacer' 566 110
    $script:lblHist = New-Object Windows.Forms.Label; $script:lblHist.Location = Pt 686 15; $script:lblHist.AutoSize = $true
    $bar5.Controls.AddRange(@($bH, $script:chkHors, $bHE, $bHT, $script:lblHist))
    $bHE.Add_Click({ try { Effacer-Selection $script:gHist 'hist' } catch { Sur-Erreur $_ } })
    $bHT.Add_Click({ try { Tout-Effacer-Genre 'hist' } catch { Sur-Erreur $_ } })
    $p5.Controls.Add($script:gHist); $p5.Controls.Add($bar5)
    $bH.Add_Click({ try { Remplir-Historique } catch { Sur-Erreur $_ } })
    $script:chkHors.Add_CheckedChanged({ try { Remplir-Historique } catch { Sur-Erreur $_ } })
    $script:gHist.Columns[0].FillWeight = 20; $script:gHist.Columns[1].FillWeight = 12
    $script:gHist.Columns[2].FillWeight = 56; $script:gHist.Columns[3].FillWeight = 14

    # ---- Onglet Tentatives reseau ----
    $p6 = New-Object Windows.Forms.TabPage; $p6.Text = 'Tentatives (réseau)'
    $script:gTent = Nouvelle-Grille @('Site demandé', 'Nombre', 'Dernière fois') $true
    $bar6 = New-Object Windows.Forms.Panel; $bar6.Dock = 'Top'; $bar6.Height = 46
    $bT = Nouveau-Bouton 'Actualiser' 8 100
    $bTE = Nouveau-Bouton 'Effacer la sélection' 116 160
    $bTT = Nouveau-Bouton 'Tout effacer' 282 110
    $script:lblTent = New-Object Windows.Forms.Label; $script:lblTent.Location = Pt 402 15; $script:lblTent.AutoSize = $true
    $bar6.Controls.AddRange(@($bT, $bTE, $bTT, $script:lblTent))
    $bTE.Add_Click({ try { Effacer-Selection $script:gTent 'tent' } catch { Sur-Erreur $_ } })
    $bTT.Add_Click({ try { Tout-Effacer-Genre 'tent' } catch { Sur-Erreur $_ } })
    $p6.Controls.Add($script:gTent); $p6.Controls.Add($bar6)
    $bT.Add_Click({ try { Remplir-Tentatives } catch { Sur-Erreur $_ } })

    # ---- Onglet Outils ----
    $p7 = New-Object Windows.Forms.TabPage; $p7.Text = 'Outils et journal'
    $txt = New-Object Windows.Forms.TextBox
    $txt.Multiline = $true; $txt.ReadOnly = $true; $txt.ScrollBars = 'Vertical'; $txt.Dock = 'Fill'
    $txt.Font = New-Object Drawing.Font('Consolas', 10)
    $bar7 = New-Object Windows.Forms.Panel; $bar7.Dock = 'Top'; $bar7.Height = 46
    $bD = Nouveau-Bouton 'Diagnostic' 8 100
    $bJ = Nouveau-Bouton 'Voir le journal' 116 130
    $bX = Nouveau-Bouton 'Tout retirer (désactiver)' 254 190
    $bM = Nouveau-Bouton 'Chercher une mise à jour' 452 190
    $bP = Nouveau-Bouton 'Code téléphone / télé' 650 190
    $bar7.Controls.AddRange(@($bD, $bJ, $bX, $bM, $bP))
    $bP.Add_Click({ try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $pin = [Microsoft.VisualBasic.Interaction]::InputBox("Choisis un code d'accès (6 chiffres ou plus) pour gérer Gardien depuis ton téléphone ou l'Explorateur TV.`r`nAdresse : http://" + $env:COMPUTERNAME + ":" + $PortWeb, 'Gardien Famille', '')
        if ($pin) {
            if ($pin.Length -lt 6) { [void][Windows.Forms.MessageBox]::Show('Code trop court (6 caractères minimum).', 'Gardien Famille') }
            else { Definir-Pin $pin; [void][Windows.Forms.MessageBox]::Show('Code enregistré.', 'Gardien Famille') }
        }
    } catch { Sur-Erreur $_ } })
    $p7.Controls.Add($txt); $p7.Controls.Add($bar7)
    $script:txtOutils = $txt
    $bD.Add_Click({ try { $script:txtOutils.Text = Texte-Diagnostic } catch { Sur-Erreur $_ } })
    $bJ.Add_Click({ try {
        if (Test-Path $FichierJournal) {
            $lignes = @(Get-Content $FichierJournal -Encoding UTF8 -Tail 300)
            [array]::Reverse($lignes)
            $script:txtOutils.Text = ($lignes -join "`r`n")
        } else { $script:txtOutils.Text = 'Journal vide.' }
    } catch { Sur-Erreur $_ } })
    $bX.Add_Click({ try {
        $rep = [Windows.Forms.MessageBox]::Show("Retirer TOUTES les restrictions de TOUS les profils (Edge, coupure, tâche automatique) ?", 'Gardien Famille', 'YesNo', 'Warning')
        if ($rep -eq 'Yes') { Retirer-Tout; [void][Windows.Forms.MessageBox]::Show('Restrictions retirées.', 'Gardien Famille') }
    } catch { Sur-Erreur $_ } })
    $bM.Add_Click({ try {
        if (Verifier-MiseAJour) {
            [void][Windows.Forms.MessageBox]::Show("Mise à jour installée. L'application va se rouvrir.", 'Gardien Famille')
            Relancer-Gardien
            $this.FindForm().Close()
        } else {
            [void][Windows.Forms.MessageBox]::Show('Aucune mise à jour disponible (ou site de mise à jour injoignable).', 'Gardien Famille')
        }
    } catch { Sur-Erreur $_ } })

    $tabs.TabPages.AddRange(@($p0, $p1, $p2, $p3, $p4, $p5, $p6, $p7))
    $tabs.Add_SelectedIndexChanged({ try {
        switch ($this.SelectedIndex) {
            0 { Remplir-Resume }
            4 { Remplir-Connexions }
            5 { Remplir-Historique }
            6 { Remplir-Tentatives }
        }
    } catch { Sur-Erreur $_ } })

    $f.Controls.Add($tabs)
    $f.Controls.Add($haut)

    # ---- profils : changement, creation, suppression ----
    $script:cbProfil.Add_SelectedIndexChanged({ try {
        if (-not $script:Maj -and $script:cbProfil.SelectedIndex -ge 0) {
            $script:Compte = $script:ListeComptes[$script:cbProfil.SelectedIndex]
            $script:NomCourant = (Profil-Courant).nom
            Remplir-Resume; Remplir-Sites; Maj-Internet; Charger-Temps
        }
    } catch { Sur-Erreur $_ } })

    $bNew.Add_Click({ try {
        $r = Dialogue-NouveauProfil
        if ($r) {
            $c = Lire-Config
            $existe = $false
            foreach ($p in $c.profils) { if ($p.compte -ieq $r.Compte) { $existe = $true } }
            if ($existe) { [void][Windows.Forms.MessageBox]::Show('Ce compte Windows a déjà un profil.', 'Gardien Famille'); return }
            if (Compte-EstAdmin $r.Compte) {
                $rep = [Windows.Forms.MessageBox]::Show("Ce compte est ADMINISTRATEUR : l'enfant pourrait contourner toutes les protections. Passe-le en compte standard dans Windows. Créer quand même le profil ?", 'Gardien Famille', 'YesNo', 'Warning')
                if ($rep -ne 'Yes') { return }
            }
            $c.profils = @($c.profils) + (Profil-Avec-Import $r.Nom $r.Compte)
            Sauver-Config $c
            Ecrire-Journal ("Profil créé : " + $r.Nom + " (" + $r.Compte + ")")
            Remplir-Profils $r.Compte
            $script:NomCourant = $r.Nom
            Appliquer-Et-Rafraichir
            Charger-Temps
        }
    } catch { Sur-Erreur $_ } })

    $bDel.Add_Click({ try {
        $p = Profil-Courant
        if (-not $p) { return }
        $rep = [Windows.Forms.MessageBox]::Show("Supprimer le profil de " + $p.nom + " ? Toutes ses restrictions seront retirées de son compte Windows.", 'Gardien Famille', 'YesNo', 'Warning')
        if ($rep -eq 'Yes') {
            Retirer-Profil-Windows $p
            $c = Lire-Config
            $c.profils = @($c.profils | Where-Object { $_.compte -ine $p.compte })
            Sauver-Config $c
            Ecrire-Journal ("Profil supprimé : " + $p.nom)
            Remplir-Profils $null
            $q = Profil-Courant
            if ($q) { $script:NomCourant = $q.nom }
            Remplir-Resume; Remplir-Sites; Maj-Internet; Charger-Temps
        }
    } catch { Sur-Erreur $_ } })

    # ---- demarrage ----
    $f.Add_Shown({ try {
        $c = Lire-Config
        if (@($c.profils).Count -eq 0) {
            # reprise automatique du compte de Maëly s'il existe (sites deja autorises repris depuis Edge)
            $auto = @(Lister-Comptes | Where-Object { $_ -match 'ma.?ly' }) | Select-Object -First 1
            if ($auto) {
                $np = Profil-Avec-Import 'Maëly' $auto
                $c.profils = @($np)
                Sauver-Config $c
                Ecrire-Journal ("Profil repris automatiquement : Maëly (" + $auto + "), " + @($np.sites).Count + " site(s).")
                [void][Windows.Forms.MessageBox]::Show("Le profil de Maëly (compte " + $auto + ") a été repris avec " + @($np.sites).Count + " site(s) autorisé(s).", 'Gardien Famille')
            } else {
                [void][Windows.Forms.MessageBox]::Show("Aucun profil pour l'instant. Crée le premier profil enfant.", 'Gardien Famille')
                $r = Dialogue-NouveauProfil
                if ($r) {
                    $c.profils = @(Profil-Avec-Import $r.Nom $r.Compte)
                    Sauver-Config $c
                    Ecrire-Journal ("Profil créé : " + $r.Nom + " (" + $r.Compte + ")")
                }
            }
        }
        Remplir-Profils $null
        $q = Profil-Courant
        if ($q) { $script:NomCourant = $q.nom; Appliquer-Et-Rafraichir; Charger-Temps }
    } catch { Sur-Erreur $_ } })

    [void]$f.ShowDialog()
}

# ================== POINT D'ENTREE ==================
if ($Installer) {
    try { Installer-Gardien } catch { Write-Host ("ERREUR : " + $_.Exception.Message) -ForegroundColor Red }
    Read-Host "Appuie sur Entree pour fermer"
    exit
}
if ($Desinstaller) {
    Retirer-Tout
    Write-Host "Verrou retire." -ForegroundColor Yellow
    Read-Host "Appuie sur Entree pour fermer"
    exit
}
if ($Serveur) {
    try { Serveur-Lancer } catch { Ecrire-Journal ("Erreur serveur : " + $_.Exception.Message) }
    exit
}
if ($Moteur) {
    try { Controler-Temps } catch { Ecrire-Journal ("Erreur controle du temps : " + $_.Exception.Message) }
    try { [void](Appliquer $false) } catch { Ecrire-Journal ("Erreur moteur : " + $_.Exception.Message) }
    exit
}
if (-not $SansMaj) {
    if (Verifier-MiseAJour) { Relancer-Gardien; exit }
}
Lancer-Gui
# FIN-GARDIEN
