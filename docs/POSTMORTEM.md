# Postmortem d'evolució: Game Boy DMG en PowerShell (v1 → v5)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Core](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Registre tècnic de l'evolució de `GameBoyDMG.ps1` des del primer prototip funcional (`v1`) fins a l'emulador complet (`v5`), detallant què buscava cada iteració, quines millores va introduir i quins errors reals van aparèixer en provar-lo.

> **Nota d'autoria:** El codi de totes les versions i aquest document han estat creats per **Gemini**.

---

## Resum d'iteracions

```mermaid
flowchart LR
    V1["v1 · GbDmg<br/>Prototip CPU+PPU"] --> V2["v2 · GbDmgV2<br/>Fil dedicat + VSync"]
    V2 --> V3["v3 · GbDmgV3<br/>APU 4 canals + waveOut"]
    V3 --> V4["v4 · GbDmgV4<br/>CALLBACK_NULL + Diagnòstic"]
    V4 --> V5["v5 · GbDmgV5<br/>XInput + Save States + MBC2"]
```

| Versió | Espai de noms | Objectiu principal | Millora clau | Problema crític detectat |
| :--- | :--- | :--- | :--- | :--- |
| **v1** | `GbDmg` | Prova de concepte funcional | CPU SM83 + PPU + MBC1/3/5 en un sol `.ps1` | Tremolor sever, *tearing* i *judder* de vídeo |
| **v2** | `GbDmgV2` | Vídeo sòlid a 60 FPS | Fil C# dedicat, doble *buffer* a VBlank, `DwmFlush`, `GbCanvas` | Error de *cast* `[uint32]` a `$palettes` (sense àudio) \vert{} \vert{} **v3** \vert{} `GbDmgV3` \vert{} Integrar APU de 4 canals \vert{} Síntesi completa + `waveOut` + Dynamic Rate Control \vert{} Àudio mut per `CALLBACK_EVENT` i manca de diagnòstic \vert{} \vert{} **v4** \vert{} `GbDmgV4` \vert{} Àudio fiable i observable \vert{} `CALLBACK_NULL`, to 440 Hz, telemetria, paletes RGB 24-bit \vert{} Sense gamepad, sense Save States i `.sav` només en sortir \vert{} \vert{} **v5** \vert{} `GbDmgV5` \vert{} Emulador complet d'ús diari \vert{} XInput, Save States (5 ranures), MBC2, auto-desat `.sav` \vert{} Error `CS0165` silenciós a `Add-Type` i barra d'estat il·legible \vert{}  ---  ## v1 (`GbDmg`) — El prototip mínim viable  * **Què pretenia:** Demostrar que una consola real de 8 bits (4,19 MHz) es pot emular a velocitat completa dins d'un únic fitxer `.ps1` sense DLL externes, delegant el nucli a C# compilat al vol (`Add-Type`) i deixant WinForms a PowerShell. * **Què feia:** * CPU Sharp SM83 completa (256 *opcodes* base + 256 `0xCB`, `DAA`, `HALT`, retard d'`EI` i les 5 interrupcions). * PPU per *scanline* (160×144) amb *Background*, *Window*, 40 *Sprites* (8×8 / 8×16, prioritat DMG) i OAM DMA (`0xFF46`). * Controladors de cartutx ROM-Only, MBC1, MBC3 (sense RTC) i MBC5, més càrrega/desat de `.sav` en obrir i tancar. * Interfície WinForms amb arrossegar i deixar anar, 4 paletes (`F1`–`F4`), pausa, reinici i turbo (`Espai`). Registres d'APU mapejats com a *stubs* muts. * **Què va fallar (Postmortem):** En provar-lo amb *Tetris*, la imatge tremolava de forma molt incòmoda per **quatre causes acumulades**: 1. **Sense sincronització a VBlank:** `RunFrame()` comptava 70.224 cicles fixos escrivint sobre un únic `FrameBuffer`. Quan un joc apagava breument l'LCD per escriure a VRAM, `LY` tornava a 0 però el comptador seguia, partint els fotogrames (*tearing*) i provocant flaixos blancs amb `ClearScreen()`. 2. **`WM_TIMER` + PowerShell al camí calent:** `System.Windows.Forms.Timer` té granularitat de ~15,6 ms i baixa prioritat. A més, cada fotograma passava per PowerShell fent `Bitmap.LockBits()` i `Marshal.Copy()`, generant *judder* constant. 3. **Escalat no enter amb *Nearest Neighbor*:** amb High-DPI, la finestra quedava a un factor decimal (p. ex. `3,88×`), creant píxels d'amplades desiguals que vibraven en fer *scroll*. 4. **Parpelleig real de 30 Hz:** els sprites alternats de la Game Boy parpellejaven molt en un monitor modern sense la inèrcia de l'LCD original.  ---  ## v2 (`GbDmgV2`) — Arquitectura multifil i vídeo estable  * **Què pretenia:** Eliminar d'arrel els defectes visuals de la `v1` i treure PowerShell del bucle de 60 FPS. * **Millores respecte a v1:** * **Doble *buffer* sincronitzat a VBlank (`LY == 144`):** la PPU pinta en un `backBuffer` i només fa `CommitFrame()` quan la pantalla està completa. S'afegeix tolerància de 3 fotogrames (`lcdOffFrames`) abans d'esborrar la pantalla si el joc apaga l'LCD. * **Fil dedicat en C# (`EmulatorRunner`):** bucle d'alta prioritat desacoblat de la UI, amb repintat controlat per `Interlocked.Exchange` perquè no s'encolin fotogrames pendents. * **VSync real amb `DwmFlush()` (`dwmapi.dll`):** sincronitzat amb el compositor de Windows (60, 120 o 144 Hz). * **Control natiu `GbCanvas`:** `Bitmap` apuntant directament a un array `int[]` fixat en memòria (`GCHandleType.Pinned`) amb `ControlStyles.Opaque`. Zero `LockBits`, zero `Marshal.Copy`, zero esborrat de fons. * **Controls de vídeo en calent:** `F5` *LCD Ghosting* (fusió 50/50 *bitwise* amb el fotograma anterior), `F6` escalat enter exacte, `F7` VSync, `F8` filtre bilineal i mida inicial exacta a 4× sumant l'alçada real del menú i la barra d'estat. * **Què va fallar (Postmortem):** * L'efecte tremolorós va desaparèixer per complet i el moviment va passar a ser totalment estable. * **Error introduït:** en reescriure `$palettes` amb `[uint32]0xFFE0F8D0`, PowerShell avaluava el literal hexadecimal de 32 bits (bit de signe a 1) com a `Int32` negatiu (`-2033456`) i llençava `InvalidCastIConvertible` en convertir-lo a `UInt32`. Continuava sense àudio.

---

## v3 (`GbDmgV3`) — Síntesi d'àudio (APU) i `waveOut`

* **Què pretenia:** Implementar el xip de so complet de 4 canals i reproduir àudio PCM estèreo en temps real (44.100 Hz / 16 bits) sense dependències externes ni trencar el VSync.
* **Millores respecte a v2:**
  * **Classe `Apu`:** *Frame Sequencer* a 512 Hz, CH1 (*Pulse + Sweep*), CH2 (*Pulse*), CH3 (*Wave RAM* de 32 mostres de 4 bits), CH4 (*Noise LFSR* de 15/7 bits), *panning* estèreo (`NR51`), volum mestre (`NR50`), mostreig per mitjana (*boxcar downsampling* 4,19 MHz → 44,1 kHz) i filtre passa-alts d'1 pol contra *DC offset* i clics.
  * **Classe `WaveOutPlayer`:** cua circular de 6 buffers *pinned* (512 mostres estèreo/buffer) sobre `winmm.dll`.
  * **Control Dinàmic de Freqüència (DRC):** varia dinàmicament els cicles per mostra en un ±1,5% segons l'ocupació de la cua d'àudio per conciliar els 59,7275 Hz de la Game Boy amb els 60,00 Hz del monitor.
  * **Menú d'Àudio:** silenci (`M`), volum (`+`/`-`) i commutadors independents per aïllar `CH1`–`CH4`.
* **Què va fallar (Postmortem):**
  * **L'àudio no sonava en absolut** per dues causes combinades:
    1. `WaveOutPlayer` feia servir `CALLBACK_EVENT` passant un `SafeWaitHandle` de .NET a Win32 i modificava manualment el bit `WHDR_DONE` dins la memòria de `WAVEHDR`. Diversos controladors d'àudio de Windows rebutgen aquesta manipulació silenciosament.
    2. **Manca d'observabilitat:** els codis de retorn de `waveOutOpen`, `waveOutPrepareHeader` i `waveOutWrite` no s'exposaven enlloc, de manera que la UI mostrava `Vol 70%` tot i no enviar cap buffer.
  * Continuava arrossegant l'error de `[uint32]` a `$palettes`.  ---  ## v4 (`GbDmgV4`) — Àudio robust, diagnòstic i correcció de tipus  * **Què pretenia:** Resoldre el silenci de la `v3`, fer observable qualsevol error del subsistema d'àudio de Windows i netejar el error de les paletes. * **Millores respecte a v3:** * **`WaveOutPlayer` amb `CALLBACK_NULL`:** elimina els *handles* d'esdeveniment entre .NET i Win32, deixa que `winmm.dll` gestioni `dwFlags` i afegeix *fallback* automàtic de `WAVE_MAPPER` al dispositiu `0`. * **Telemetria i prova aïllada:** nou menú **Provar so (to 440 Hz)** (verifica la sortida Win32 sense carregar ROM), finestra **Diagnòstic d'àudio** (dispositius, `OpenError`, `PrepareError`, `WriteError`, buffers enviats/en cua, pic PCM i registres `NR50`/`NR51`/`NR52`) i indicador `[SO]` o codi d'error a la barra d'estat. * **Correcció de `$palettes`:** s'envien enters positius RGB de 24 bits (`0xE0F8D0`) des de PowerShell i C# aplica el canal alfa `0xFF000000`, compatible amb Windows PowerShell 5.1 i PowerShell 7+.
* **Què va fallar / mancances detectades (Postmortem):**
  * Vídeo, àudio i paletes queden estables i sense errors de consola.
  * En ús real faltaven funcions clau: només admetia teclat, no tenia *Save States*, no suportava cartutxos **MBC2** i els `.sav` només es desaven en tancar ordenadament la finestra (risc de pèrdua si el procés es tancava de cop).

---

## v5 (`GbDmgV5`) — XInput, Save States, MBC2 i auto-desat

* **Què pretenia:** Portar l'emulador a una eina completa d'ús diari amb comandament, instantànies de memòria i protecció de partides.
* **Millores respecte a v4:**
  * **Suport natiu XInput (`XInputReader`):** autodetecció de `xinput1_4.dll` → `1_3` → `9_1_0`, re-escaneig de baix consum, D-Pad + stick esquerre + gatell de turbo (`RT`/`RB`) i disposició intercanviable Xbox / Nintendo (`B=A, A=B`). Teclat i comandament es combinen amb màscares separades (`kb & pad`) en lògica activa baixa perquè no es trepitgin.
  * **Save States (5 ranures `.st1`–`.st5`, `F9`/`F10`, tecles `1`–`5`):** serialització binària completa (CPU, memòries, MBC, timers, PPU + *framebuffer* i estat intern dels 4 canals de l'APU) amb capçalera `"GBST"` i validació d'integritat per *hash* FNV-1a. S'intercepta `F10` per evitar que WinForms obri la barra de menús.
  * **MBC2 + Auto-desat `.sav` en calent:** suport per als 512 × 4 bits de RAM de l'MBC2 i detecció d'escriptures (`ramDirty` + `ConsumeDirtySaveRam(1500)`) que bolca el `.sav` a disc automàticament 1,5 s després de desar partida.
* **Què va fallar inicialment (ja corregit a la v5 final):**
  1. **Error de compilació C# `CS0165` emmascarat:** a `XInputReader.Poll`, declarar `XINPUT_STATE st;` sense inicialitzar va fer fallar `Add-Type`. Sense `-ErrorAction Stop`, l'script continuava executant-se amb `$script:audio` i `$script:runner` a `$null`, disparant una cascada d'errors enganyosos (`RecentPeak`, `Stop()`, `Dispose()`, `NativeMethods`). Resolt inicialitzant `st = new XINPUT_STATE()` i tancant `Add-Type` en un `try/catch` bloquejant.
  2. **Barra d'estat il·legible:** en tenir `$form.BackColor = Black`, el `StatusStrip` heretava el fons negre però conservava el text fosc de Windows. Resolt aplicant tema fosc explícit (`FromArgb(30, 30, 30)` amb text `Gainsboro`/`White`).

---

## Postmortem addicional: visor web (`docs/index.html`)

En construir el visor de documentació per a GitHub Pages va aparèixer un patró d'error idèntic al de `Add-Type`:

* **Símptoma:** la pàgina mostrava `No s'ha pogut carregar ./GUIA_TECNICA.md` malgrat que el fitxer existia.
* **Causa real:** la URL del CDN d'Highlight.js apuntava al mòdul Node/CommonJS (`lib/common.min.js`) en lloc del *bundle* de navegador (`build/highlight.min.js`), deixant `hljs` a `undefined`. Com que `fetch()` i el renderitzat compartien el mateix `try/catch`, l'excepció `highlightElement` mostrava el missatge de fitxer no trobat.
* **Correcció:** canvi als *bundles* de navegador (`cdn-release/build/...`), comprovacions defensives (`if (window.hljs)` / `if (window.mermaid)`) i botó **GitHub** a la barra superior amb autodetecció d'URL a `*.github.io`.

---

## Lliçons tècniques clau

1. **Desacobla sempre els fils en temps real de WinForms:** el salt més gran del projecte (de `v1` a `v2`) va ser moure el bucle a un fil C# dedicat amb memòria *pinned* i VSync per `DwmFlush`.
2. **No emmascaris mai errors de frontera:** tant a `Add-Type` (`v5`), com a P/Invoke de `winmm.dll` (`v3`), com a llibreries de CDN (`index.html`), un error silenciós a la inicialització acaba produint símptomes confusos molt més avall.
3. **Observabilitat abans que endevinar:** afegir el to de prova de 440 Hz i la finestra de diagnòstic d'àudio a la `v4` va reduir la depuració de minuts d'assaig i error a un sol clic.
