# Sistema de Plugins i Visualitzadors Musicals (GbCgbV9Dev)

A **GbCgbV9Dev**, els plugins de visualització són processos independents que es connecten en temps real al servidor *Named Pipe* de l'APU (`\\.\pipe\GbCgbV9Dev_MusicVis`) per rebre l'estat de síntesi d'àudio a ~60 Hz sense bloquejar ni alentir el nucli d'emulació.

---

## 1. Arquitectura i descobriment automàtic

Quan l'usuari obre el menú **Dev → Visualitzadors musicals**, la interfície principal (`ui\10-MainForm.ps1`) escaneja dinàmicament la carpeta `visualizers\` cada vegada que es desplega el submenú:

1. **Detecció:** Llista tots els fitxers `*.ps1` dins de `visualizers\` (per convenció anomenats `vis-<nom>.ps1`).
2. **Activació del servidor:** En fer clic sobre un plugin, l'emulador comprova si `$script:runner.MusicPipe.IsRunning` és actiu; si està aturat, crida automàticament `MusicPipe.Start()`.
3. **Execució aïllada:** Llança `powershell.exe` (o `pwsh.exe`) amb `-NoProfile -ExecutionPolicy Bypass -File "<ruta>"` com a procés fill del sistema operatiu (`System.Diagnostics.Process`).
4. **Tancament coordinat:** Quan es tanca la finestra principal de l'emulador, envia `CloseMainWindow()` a tots els processos llançats des del menú.

> **Restricció de connexió única:** `ApuMusicPipeServer` admet **1 client connectat simultàniament**. Cal tancar el visualitzador actiu abans d'obrir-ne un altre (o connectar-s'hi des d'un client extern).

---

## 2. Protocol de telemetria `GBMV` v1 (Binari, 128 bytes)

Per defecte (`MusicPipeFormat.Binary`), el servidor emet un paquet binari fix de **128 bytes en format Little-Endian** a cada fotograma renderitzat (tant a velocitat 1x com en mode Turbo).

| Offset | Mida | Tipus C# | Camp | Descripció i rang de valors |
| :--- | :--- | :--- | :--- | :--- |
| `0` | 4 B | `char[4]` | `Magic` | Signatura ASCII `"GBMV"` (`0x47 0x42 0x4D 0x56`). |
| `4` | 2 B | `uint16` | `Version` | Versió de l'esquema (actualment `1`). |
| `6` | 2 B | `uint16` | `Format` | `1` = Binari (`128 B`), `2` = JSON per línia. |
| `8` | 4 B | `uint32` | `Frame` | Comptador incremental de fotogrames emesos. |
| `12` | 4 B | `uint32` | `TimestampMs` | Marca de temps del sistema (`Environment.TickCount`). |
| `16` | 1 B | `byte` | `Nr50` | Volum màster estèreo: bits `4..6` = Esquerra (`0..7`), bits `0..2` = Dreta (`0..7`). |
| `17` | 1 B | `byte` | `Nr51` | Mesclador estèreo (Pan): bits `4..7` = CH1..4 Esquerra, bits `0..3` = CH1..4 Dreta. |
| `18` | 1 B | `byte` | `ChMask` | Màscara de canals actius (NR52): bit `0` = CH1, bit `1` = CH2, bit `2` = CH3, bit `3` = CH4. |
| `19` | 1 B | `byte` | `Reserved0` | Byte d'alineació (`0x00`). |
| `20` | 4 B | `float` | `Ch1FreqHz` | Freqüència instantània del Canal 1 en Hz (IEEE 754). |
| `24` | 4 B | `float` | `Ch2FreqHz` | Freqüència instantània del Canal 2 en Hz (IEEE 754). |
| `28` | 4 B | `float` | `Ch3FreqHz` | Freqüència instantània del Canal 3 en Hz (IEEE 754). |
| `32` | 4 B | `float` | `Ch4FreqHz` | Freqüència estimada del rellotge LFSR del Canal 4 en Hz. |
| `36` | 1 B | `byte` | `Ch1Vol` | Volum d'envolupant actual del Canal 1 (`0..15`). |
| `37` | 1 B | `byte` | `Ch1Duty` | Cicle de treball del Canal 1 (`0` = 12.5%, `1` = 25%, `2` = 50%, `3` = 75%). |
| `38` | 1 B | `byte` | `Ch2Vol` | Volum d'envolupant actual del Canal 2 (`0..15`). |
| `39` | 1 B | `byte` | `Ch2Duty` | Cicle de treball del Canal 2 (`0..3`). |
| `40` | 1 B | `byte` | `Ch3VolShift` | Nivell de sortida del Canal 3 (`0` = Mut, `1` = 100%, `2` = 50%, `3` = 25%). |
| `41` | 1 B | `byte` | `Ch4Vol` | Volum d'envolupant actual del Canal 4 (`0..15`). |
| `42` | 1 B | `byte` | `Ch4Div` | Codi divisor de freqüència del soroll (`0..7`). |
| `43` | 1 B | `byte` | `Ch4Shift` | Desplaçament del rellotge LFSR del soroll (`0..15`). |
| `44` | 1 B | `byte` | `Ch4Width7` | Amplada del registre LFSR (`0` = 15 bits, `1` = 7 bits metàl·lic). |
| `45` | 3 B | `byte[3]` | `Reserved1` | Bytes d'alineació (`0x00, 0x00, 0x00`). |
| `48` | 16 B | `byte[16]` | `WaveRam` | Memòria d'ona `0xFF30–0xFF3F` (32 mostres de 4 bits; nibble alt = mostra parella). |
| `64` | 16 B | `sbyte[16]` | `ScopeCh1` | 16 mostres recents de la forma d'ona del Canal 1 (`-128..127`). |
| `80` | 16 B | `sbyte[16]` | `ScopeCh2` | 16 mostres recents de la forma d'ona del Canal 2 (`-128..127`). |
| `96` | 16 B | `sbyte[16]` | `ScopeCh3` | 16 mostres recents de la forma d'ona del Canal 3 (`-128..127`). |
| `112` | 16 B | `sbyte[16]` | `ScopeCh4` | 16 mostres recents de la forma d'ona del Canal 4 (`-128..127`). |

### Mode alternatiu JSON (`MusicPipeFormat.JsonLine`)

Si s'estableix `MusicPipe.Format = [GbCgbV9Dev.MusicPipeFormat]::JsonLine`, el servidor envia una línia UTF-8 acabada en `\n` per fotograma:

```json
{"magic":"GBMV","v":1,"frame":1204,"tMs":984120,"nr50":119,"nr51":255,"chMask":15,"ch1":{"hz":440,"vol":12,"duty":2},"ch2":{"hz":329.63,"vol":10,"duty":1},"ch3":{"hz":110,"volShift":1},"ch4":{"hz":2400,"vol":6,"width7":0},"wave":"0123456789ABCDEFFEDCBA9876543210"}

```

---

## 3. Regles de disseny i bones pràctiques

1. **Paleta de colors unificada:** Per mantenir coherència amb l'oscil·loscopi intern de l'emulador, assigna sempre aquests colors als canals:
* **Canal 1 (Pulse + Sweep):** Verd (`RGB: 80, 225, 125`)
* **Canal 2 (Pulse):** Blau (`RGB: 80, 185, 255`)
* **Canal 3 (Wave):** Groc (`RGB: 248, 212, 65`)
* **Canal 4 (Noise):** Morat (`RGB: 190, 110, 255`)


2. **Filtrat de canals en silenci:** Un canal pot conservar l'última freqüència escrita als registres tot i estar mut. Dibuixa'l només si es compleixen totes dues condicions:
* El volum és superior a zero (`Ch1Vol`, `Ch2Vol`, `Ch4Vol` > `0`, o `Ch3VolShift` entre `1` i `3`).
* El bit corresponent a `ChMask` està actiu (`($chMask -eq 0) -or (($chMask -band $bit) -ne 0)`).


3. **Lectura en segon pla i tancament sense bloquejos:**
* Mai cridis `$client.Read(...)` des del fil de la interfície gràfica (WinForms/D3D); fes servir un `[runspace]` separat amb un `[hashtable]::Synchronized(...)` protegit per `[System.Threading.Monitor]`.
* Desa la referència del *stream* a `$shared.Client` i crida `$shared.Client.Dispose()` dins de `Add_FormClosing` abans de sortir. Això desbloqueja `Read()` a l'instant i evita que la finestra quedi congelada si no arriben paquets.


4. **Renderitzat accelerat per GPU (Direct3D 9):**
* Per a esteles, partícules o geometria 3D a 60 FPS sense dependències externes, declara la interfície COM de `d3d9.dll` via `Add-Type` amb vèrtexs transformats (`D3DFVF_XYZRHW | D3DFVF_DIFFUSE`) i activa la barreja additiva (`D3DRS_SRCBLEND = D3DBLEND_SRCALPHA`, `D3DRS_DESTBLEND = D3DBLEND_ONE`).



---

## 4. Plantilla mínima per crear un plugin nou

Desa aquest codi com a **`visualizers\vis-plantilla.ps1`** per disposar d'una base funcional amb reconnexió automàtica, lectura binària `GBMV` i tancament net:

```powershell
# ==============================================================================
# visualizers/vis-plantilla.ps1
# Plantilla base per a plugins visuals de GbCgbV9Dev (Named Pipe GBMV v1)
# ==============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Core

$shared = [hashtable]::Synchronized(@{
    PipeName  = "GbCgbV9Dev_MusicVis"
    SyncLock  = (New-Object object)
    StopFlag  = $false
    Client    = $null
    Connected = $false
    Frame     = [uint32]0
    Ch1Hz     = 0.0; Ch1Vol = 0
    Ch2Hz     = 0.0; Ch2Vol = 0
    Ch3Hz     = 0.0; Ch3Shift = 0
    Ch4Vol    = 0
    Wave      = (New-Object byte[] 32)
})

# --- Fil lector del Named Pipe ---
$rs = [runspacefactory]::CreateRunspace()$rs.Open()
$rs.SessionStateProxy.SetVariable("shared", $shared)

$worker = [powershell]::Create()
$worker.Runspace =$rs
[void]$worker.AddScript({
    while (-not $shared.StopFlag) {
        $client =$null
        try {
            $client = New-Object System.IO.Pipes.NamedPipeClientStream(
                ".", $shared.PipeName,
                [System.IO.Pipes.PipeDirection]::In,
                [System.IO.Pipes.PipeOptions]::Asynchronous
            )
            $client.Connect(500)
            $shared.Client =$client

            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try { $shared.Connected =$true }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

            $buf = New-Object byte[] 4096
            $acc = New-Object byte[] 16384$len = 0

            while (-not $shared.StopFlag -and$client.IsConnected) {
                $n =$client.Read($buf, 0,$buf.Length)
                if ($n -le 0) { break }
                if (($len +$n) -gt $acc.Length) {$len = 0 }
                [Array]::Copy($buf, 0,$acc, $len,$n)
                $len +=$n

                while ($len -ge 128) {
                    if ($acc[0] -eq 0x47 -and$acc[1] -eq 0x42 -and $acc[2] -eq 0x4D -and$acc[3] -eq 0x56) {
                        $frame  = [System.BitConverter]::ToUInt32($acc, 8)
                        $mask   = [int]$acc[18]
                        $c1Hz   = [double][System.BitConverter]::ToSingle($acc, 20)
                        $c2Hz   = [double][System.BitConverter]::ToSingle($acc, 24)
                        $c3Hz   = [double][System.BitConverter]::ToSingle($acc, 28)
                        $c1Vol  = if (($mask -eq 0) -or (($mask -band 1) -ne 0)) { [int]$acc[36] } else { 0 }
                        $c2Vol  = if (($mask -eq 0) -or (($mask -band 2) -ne 0)) { [int]$acc[38] } else { 0 }
                        $c3Sh   = if (($mask -eq 0) -or (($mask -band 4) -ne 0)) { [int]$acc[40] } else { 0 }
                        $c4Vol  = if (($mask -eq 0) -or (($mask -band 8) -ne 0)) { [int]$acc[41] } else { 0 }

                        [System.Threading.Monitor]::Enter($shared.SyncLock)
                        try {
                            $shared.Frame    =$frame
                            $shared.Ch1Hz    =$c1Hz; $shared.Ch1Vol =$c1Vol
                            $shared.Ch2Hz    =$c2Hz; $shared.Ch2Vol =$c2Vol
                            $shared.Ch3Hz    =$c3Hz; $shared.Ch3Shift =$c3Sh
                            $shared.Ch4Vol   =$c4Vol
                            for ($i = 0; $i -lt 16; $i++) {$b = $acc[48 +$i]
                                $shared.Wave[$i * 2]     = [byte](($b -shr 4) -band 0x0F)
                                $shared.Wave[$i * 2 + 1] = [byte]($b -band 0x0F)
                            }
                        }
                        finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

                        $rem =$len - 128
                        if ($rem -gt 0) { [Array]::Copy($acc, 128, $acc, 0,$rem) }
                        $len =$rem
                    }
                    else {
                        $rem =$len - 1
                        if ($rem -gt 0) { [Array]::Copy($acc, 1, $acc, 0,$rem) }
                        $len =$rem
                    }
                }
            }
        }
        catch {}
        finally {
            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try { $shared.Connected =$false }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
            $shared.Client =$null
            if ($null -ne $client) { try {$client.Dispose() } catch {} }
        }
        if (-not $shared.StopFlag) { Start-Sleep -Milliseconds 300 } } }) [void]$worker.BeginInvoke()

# --- Finestra del plugin ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "Plugin Personalitzat - GbCgbV9Dev"
$form.ClientSize = New-Object System.Drawing.Size(640, 360)$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(14, 16, 22)

$panel = New-Object System.Windows.Forms.Panel
$panel.Dock = "Fill"
$pi = $panel.GetType().GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]$([System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic))
if ($null -ne$pi) { $pi.SetValue($panel, $true,$null) }

$panel.Add_Paint({
    param($s,$e)
    $g =$e.Graphics
    $g.Clear([System.Drawing.Color]::FromArgb(14, 16, 22))

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        $conn =$shared.Connected
        $frm  =$shared.Frame
        $v1 =$shared.Ch1Vol; $h1 =$shared.Ch1Hz
        $v2 =$shared.Ch2Vol; $h2 =$shared.Ch2Hz
        $v3 =$shared.Ch3Shift; $h3 =$shared.Ch3Hz
        $v4 =$shared.Ch4Vol
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $font = New-Object System.Drawing.Font("Consolas", 10)
    $st = if ($conn) { "Connectat \vert{} Frame #$frm" } else { "Esperant emulador..." }
    $g.DrawString($st, $font, [System.Drawing.Brushes]::Gainsboro, 16, 16)$g.DrawString(("CH1: {0:F1} Hz (V:{1}) | CH2: {2:F1} Hz (V:{3}) | CH3: {4:F1} Hz (S:{5}) | CH4 V:{6}" -f $h1, $v1,$h2, $v2,$h3, $v3,$v4), $font, [System.Drawing.Brushes]::LightGreen, 16, 44)$font.Dispose()
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 16$timer.Add_Tick({ if (-not $panel.IsDisposed) {$panel.Invalidate() } })

$form.Add_Shown({$timer.Start() })
$form.Add_FormClosing({$timer.Stop()
    $shared.StopFlag =$true
    if ($null -ne $shared.Client) { try {$shared.Client.Dispose() } catch {} }
})
$form.Add_FormClosed({ [System.Environment]::Exit(0) })

$form.Controls.Add($panel)
[void]$form.ShowDialog()

```

---

## 5. Plugins externs en altres llenguatges (C#, Python, Rust, C++)

Qualsevol executable extern pot consumir el mateix *Named Pipe* sense necessitat d'estar escrit en PowerShell:

1. Activa **Dev → Visualitzadors musicals → Named Pipe MusicVis actiu** a l'emulador.
2. Obre el fitxer de sistema **`\\.\pipe\GbCgbV9Dev_MusicVis`** en mode lectura binària (`GENERIC_READ` / `PipeDirection.In`).
3. Llegeix blocs de **128 bytes** comprovant els 4 primers bytes (`0x47 0x42 0x4D 0x56`) i interpreta els camps segons la taula de la secció 2.

---

## 6. Depuració d'un plugin nou

1. **Verifica el flux base:** Abans de depurar el teu gràfic, executa `visualizers\vis-test-telemetry.ps1` per confirmar que l'emulador emet paquets a ~60 Hz i que la ROM activa els canals esperats.
2. **Prova en consola independent:** Llança el nou script des d'una consola (`powershell -NoProfile -ExecutionPolicy Bypass -File .\visualizers\vis-nou.ps1`) per veure directament qualsevol excepció de sintaxi o de GDI+/Direct3D abans de provar-lo des del menú **Dev**.
3. **Allibera el pipe:** Assegura't que no queda cap instància oberta en segon pla abans de reconnectar un segon visualitzador.
