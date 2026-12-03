# Lume Desk para macOS — especificação do app nativo

> Especificação para quem vai construir o app (Antigravity ou outro agente). Escrita em 2026-12-03 a partir do
> código do host Linux (`host/lume_desk.py`, `host/ble_link.py`, `host/weather.py`) e do firmware
> (`firmware/main/link.c`, `firmware/main/ble.c`, `firmware/sdkconfig.defaults`) no commit `237d59a`.
> **O firmware não muda.** Todo o trabalho é um app novo para o Mac que fala o mesmo protocolo.
> **O host Linux continua igual**: não editar nada em `host/` nem em `firmware/`.

## 0. Decisões já tomadas pelo usuário

| Assunto | Decisão |
|---|---|
| Linguagem | **App nativo em Swift** (não Python). Sem dependências de terceiros. |
| Ligação | **Cabo USB e Bluetooth LE**, como no Linux: USB quando o cabo está ligado, BLE quando não está. |
| Notificações do macOS | **Obrigatórias na primeira versão.** |
| Player | **App do Spotify** para macOS. |
| Código do protocolo | Reimplementado em Swift dentro do app (não compartilha código com o host Linux). |

## 1. Ambiente do Mac de destino (conferido em 2026-12-03)

- macOS **15.7.2 Sequoia** (build 24G325), **Intel x86_64** (não é Apple Silicon).
- **Sem Xcode**: só as Command Line Tools, com Swift 6.2.3. O app tem que compilar com **Swift Package Manager**
  (`swift build`) e um script que monta o `.app`. Se o agente preferir instalar o Xcode, tudo bem, mas o
  script de build sem Xcode precisa continuar funcionando.
- Homebrew 5.1.3, Python 3.9.6 do sistema (não usar).
- **Atenção:** em 2026-12-03 a placa ligada neste Mac **não estava com o firmware do Lume Desk**. O log do boot
  mostra outro programa (`ESP_PanelHost`, `parse_json: array size = 17`, `Timer created: Timer1…4`,
  `Setup done`), e ela não respondeu às linhas do protocolo. Antes da etapa 2 da seção 17, confirmar com o usuário
  qual placa é esta e gravar o firmware do Lume Desk (README do repositório, seção "Compilar e gravar"; no Mac a
  porta é `/dev/cu.usbserial-*` e a gravação é a 115200).
- Spotify instalado em `/Applications/Spotify.app` (bundle id `com.spotify.client`).
- O banco do Centro de Notificações existe e tem o formato descrito na seção 8 (conferido neste Mac).
- Placa ligada no cabo (conferido): a porta é **`/dev/cu.usbserial-1460`**, driver nativo da Apple
  (`IOTTYBaseName = "usbserial-"`), USB `idVendor 0x1a86` / `idProduct 0x7523`. O número (`1460`) depende da
  porta USB física: o app tem que achar a porta pelo IOKit, não fixar o nome. Detalhes do DTR/RTS na seção 11.

## 2. O que o app faz

Um app de barra de menus (sem ícone no Dock) que, enquanto o Mac está ligado:

1. Manda ao gadget, a cada 2 s, o uso de CPU, RAM e disco, o relógio e o estado do Spotify.
2. Manda a previsão do tempo de Brasília (Open-Meteo), buscada a cada 30 min e reenviada a cada 10 s.
3. Manda cada notificação nova do macOS.
4. Manda a capa do álbum quando o gadget pede.
5. Recebe os botões ⏮ ⏯ ⏭ do gadget e controla o Spotify.
6. Usa o cabo USB quando ele está ligado; sem cabo, usa Bluetooth LE.
7. Inicia sozinho no login.

## 3. Arquitetura

```
mac/                                   (pasta nova na raiz do repositório)
  Package.swift                        swift-tools-version 5.9+, plataforma .macOS(.v13)
  Sources/LumeDesk/
    App.swift                          @main, NSApplication + NSStatusItem (ou SwiftUI MenuBarExtra)
    Controller.swift                   orquestra timers, estado e roteamento USB/BLE
    Protocol/
      LineCodec.swift                  crc8, encode(line) -> Data, decode(raw) -> String?, LineSplitter
      Clean.swift                      clean(_:limit:)
      Messages.swift                   construtores das linhas S/T/M/N/W/H/A/P/X e parser de C/R
    Links/
      SerialLink.swift                 porta serial CH340 (termios, IOKit para achar a porta)
      BLELink.swift                    CoreBluetooth central, filas de escrita
      SnapshotReceiver.swift           "SNAP w h" + RGB565 cru -> PNG
    Sources/
      SystemStats.swift                CPU (host_statistics), RAM (vm_statistics64), disco (statfs)
      Clock.swift                      linha T em português
      Spotify.swift                    AppleScript + DistributedNotificationCenter
      Cover.swift                      download, corte 240×240, RGB565 LE, pedaços base64
      Weather.swift                    Open-Meteo
      Notifications.swift              leitura do banco do usernoted (SQLite3 do sistema)
    Support/
      Log.swift                        os.Logger + arquivo ~/Library/Logs/LumeDesk/lume-desk.log
      Permissions.swift                estado de Bluetooth, Automação e Acesso Total ao Disco
      Settings.swift                   UserDefaults
  Tests/LumeDeskTests/                 XCTest: vetores da seção 13
  Resources/Info.plist
  scripts/build-app.sh                 swift build -c release + monta "Lume Desk.app" + assina
  scripts/install.sh                   copia para /Applications e abre
  README.md                            como compilar, instalar, dar permissões e testar
```

- Sem sandbox (o app lê o banco de outro processo, abre porta serial e manda Apple Events). Sem hardened runtime
  (não vai ser notarizado). Sem dependências externas: só Foundation, AppKit, CoreBluetooth, IOKit, SQLite3
  (`import SQLite3`), CoreGraphics/ImageIO, os.
- Concorrência: um `DispatchQueue` serial (`linkQueue`) é dono de todo o estado de envio (USB, BLE, filas,
  capa). Timers, Spotify e UI ficam na main queue. A leitura do banco e o download da capa/tempo rodam em
  background e entregam o resultado no `linkQueue`. Evitar `Thread.sleep` no main thread.
- Swift 6: pode usar o modo de linguagem 5 (`swiftLanguageVersions: [.v5]`) para não brigar com
  checagem estrita de concorrência em CoreBluetooth/IOKit.

### Info.plist (obrigatório)

| Chave | Valor |
|---|---|
| `CFBundleIdentifier` | `com.lumedesk.mac` |
| `CFBundleName` / `CFBundleDisplayName` | `Lume Desk` |
| `CFBundleExecutable` | `LumeDesk` |
| `CFBundlePackageType` | `APPL` |
| `CFBundleShortVersionString` / `CFBundleVersion` | `1.0.0` / `1` |
| `LSMinimumSystemVersion` | `13.0` |
| `LSUIElement` | `true` (só barra de menus) |
| `NSBluetoothAlwaysUsageDescription` | "O Lume Desk usa Bluetooth para enviar dados ao gadget quando ele não está no cabo." **Sem esta chave o app é encerrado pelo sistema ao tocar no CoreBluetooth.** |
| `NSAppleEventsUsageDescription` | "O Lume Desk lê a música do Spotify e usa os botões do gadget para controlá-lo." |

### Assinatura (importante para as permissões)

As permissões do macOS (TCC: Bluetooth, Automação, Acesso Total ao Disco) ficam presas à assinatura do app.
Com assinatura ad-hoc (`codesign -s -`) cada build tem uma assinatura nova e **o macOS esquece as permissões a
cada recompilação**. Por isso:

1. `scripts/build-app.sh` aceita a variável `SIGN_IDENTITY`. Padrão: `"Lume Desk Local"`.
2. O README explica como criar uma vez esse certificado autoassinado: Acesso às Chaves > Assistente de
   Certificado > Criar um Certificado…, nome `Lume Desk Local`, tipo "Assinatura de Código".
3. Se o certificado não existir, o script avisa e cai para ad-hoc (`-`).
4. Comando: `codesign --force --sign "$SIGN_IDENTITY" --identifier com.lumedesk.mac "Lume Desk.app"`.

O app deve morar sempre no mesmo caminho: `/Applications/Lume Desk.app`.

## 4. Protocolo (igual ao do firmware; não mudar)

Uma linha por mensagem, UTF-8, campos separados por TAB (`\t`). **Toda linha nos dois sentidos termina com
`\t~xx\n`**, em que `xx` é o CRC-8 (polinômio 0x07, valor inicial 0, sem reflexão, sem XOR final) dos bytes
UTF-8 antes do `\t~`, em hexadecimal **minúsculo** com 2 dígitos.

```swift
func crc8(_ data: some Sequence<UInt8>) -> UInt8 {
    var c: UInt8 = 0
    for b in data {
        c ^= b
        for _ in 0..<8 { c = (c & 0x80) != 0 ? (c << 1) ^ 0x07 : (c << 1) }
    }
    return c
}
// encode: body + "\t~" + String(format: "%02x", crc8(body.utf8)) + "\n"
```

**Recebendo** (USB ou BLE, cada um com o seu buffer): juntar os bytes, separar por `\n`, tirar espaços e `\r`
das pontas, decodificar UTF-8 (com substituição). Para conferir: separar no **último** `\t~`. Se não houver
ou se o resto não tiver exatamente 2 caracteres hexadecimais, descartar. Conferir o CRC do corpo. Guardar só os
últimos 1024 bytes de uma linha sem fim (é lixo de log).

### Do Mac para o gadget

| Linha | Campos | Quando |
|---|---|---|
| `S` | `S\tcpu\tram\tdisco`: inteiros 0–100 | a cada 2 s |
| `T` | `T\thh:mm\tdata\tdias` (seção 6) | a cada 2 s |
| `M` | `M\testado\ttítulo\tARTISTA\tálbum\tid-da-capa`. Estado: `playing`, `paused` ou `stopped`. Título até 100 caracteres, artista até 80 **em maiúsculas**, álbum até 80, todos passando por `clean()`. id da capa: 10 dígitos hexadecimais minúsculos, ou vazio | a cada 2 s, e logo que mudar |
| `N` | `N\thh:mm\tapp\ttítulo\tcorpo` (app até 40, título até 120, corpo até 220, todos por `clean()`) | a cada notificação nova |
| `W` | `W\tCIDADE\ttemp°\ttipo\tcondição\tdetalhe` (seção 9) | depois de cada busca e a cada 10 s |
| `H` | `H\ti\thora\ttipo\ttemp°`, i = 0 a 5 | junto com o `W` |
| `A` | `A\tid\toffset\tbase64` (seção 7) | só quando o gadget pede com `R` |
| `P` | `P\tpágina`, 0 a 2 | pelo menu (testes) |
| `X` | `X` | pelo menu, **só pelo USB**: print da tela |

Com o Spotify fechado: `M\tstopped\t\t\t\t` (campos vazios, 6 campos no total).

### Do gadget para o Mac

| Linha | Ação |
|---|---|
| `C\tprev`, `C\ttoggle`, `C\tnext` | Spotify: `previous track`, `playpause`, `next track` |
| `R\tid\toffset` | mandar a capa `id` a partir de `offset` (seção 7) |

Pela serial também chegam linhas de log do ESP32 sem CRC. Ignorá-las, mas registrar no log as que começam com
`E (` ou `W (`, ou que contêm `Guru`, `Backtrace`, `rst:0x` ou `abort()`. Linha que começa com `C\t` ou `R\t` e
falha no CRC: registrar "linha corrompida descartada".

### Limites do firmware que o app precisa respeitar

- Linha de até 2048 bytes (o `clean()` garante isso).
- O firmware aceita no máximo **6 campos**: `split()` com `max = 7` faz o 7º campo grudar no 6º. Nunca mandar
  TAB dentro de um campo.
- `S` tem exatamente 4 campos; `N` exatamente 5; `W` 6; `H` 5; `P` 2; `T` 3 ou 4; `M` 4 a 6.
- Linha `M` com id de capa que não tenha 0 ou 10 caracteres hexadecimais minúsculos é **descartada** pelo firmware.

### `clean(s, limit)`

1. Remover tags HTML: regex `<[^>]+>` → "".
2. Decodificar entidades HTML (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&#39;`, `&#NNN;`, `&#xHH;`, `&nbsp;`).
3. Trocar cada sequência de `\t`, `\r` e `\n` por um espaço. Tirar espaços das pontas.
4. Se tiver mais que `limit` **unicode scalars**, cortar em `limit − 1` e acrescentar `…` (U+2026).

## 5. Roteamento USB × Bluetooth

Regra do host Linux, mantida:

1. Cada linha é tentada primeiro pelo USB. Se a porta não está aberta, tenta abrir. Se abrir ou escrever falhar,
   fecha a porta e manda a mesma linha pelo BLE (se o BLE estiver pronto; senão a linha é perdida, e o reenvio
   de 2 s cobre).
2. Para não ficar tentando abrir uma porta que não existe a cada linha, o app procura a porta no máximo uma vez
   a cada 2 s (ou usa as notificações de IOKit de dispositivo USB conectado/desconectado, o que é melhor).
3. **Diferente do Linux** (lá isso é um defeito): enquanto o USB estiver aberto, o app **desconecta o BLE**
   (`cancelPeripheralConnection`) e não reconecta. Motivo: o firmware manda os botões `C` e os pedidos `R`
   **pelos dois caminhos ao mesmo tempo**, então com os dois ligados cada toque no botão viraria dois comandos.
   Além disso, o firmware aceita **uma única conexão BLE** (`CONFIG_BT_NIMBLE_MAX_CONNECTIONS=1`), e liberá-la
   deixa o notebook Linux conectar. Quando a porta USB fecha, o BLE volta a conectar.
4. O menu mostra o caminho atual: "USB", "Bluetooth" ou "Desconectado".

## 6. Medidores e relógio

### CPU

`host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, …)` → `cpu_ticks[USER, SYSTEM, IDLE, NICE]`. Guardar
a leitura anterior; `cpu = round(100 × (1 − Δidle / Δtotal))`, com total = user + system + idle + nice. Primeira
leitura (ou Δtotal = 0): 0.

### RAM ("Memória usada" do Monitor de Atividade, não `1 − livre/total`)

`host_statistics64(…, HOST_VM_INFO64, …)` → `vm_statistics64`. Com `page = vm_kernel_page_size`:

```
app        = (internal_page_count − purgeable_count) × page
wired      = wire_count × page
compressed = compressor_page_count × page
used       = app + wired + compressed
ram        = round(100 × used / hw.memsize)    // sysctlbyname("hw.memsize")
```

Limitar a 0…100. Conferir com o Monitor de Atividade (aba Memória, "Memória usada"): deve bater com ±2 pontos.

### Disco

No APFS, `/` é o volume do sistema, que é só leitura. Medir **`/System/Volumes/Data`** com `statfs`:
`used = (f_blocks − f_bfree) × f_bsize`, `avail = f_bavail × f_bsize`, `disk = round(100 × used / (used + avail))`.
Conferir com o Utilitário de Disco (deve bater com ±2 pontos); se divergir muito, usar
`URLResourceValues.volumeTotalCapacity` e `volumeAvailableCapacityForImportantUsage`.

### Relógio (linha T)

Fuso e hora locais do Mac. Nomes fixos em português (não depender do idioma do sistema):

```
DIAS  = ["seg","ter","qua","qui","sex","sáb","dom"]   // segunda = 0
MESES = ["jan","fev","mar","abr","mai","jun","jul","ago","set","out","nov","dez"]
T\t{HH}:{MM}\t{dia}, {d} {mês}\t{Dia-1} {d-1}|{Dia} {d}|{Dia+1} {d+1}
```

- Hora e minuto com 2 dígitos; o dia do mês sem zero à esquerda.
- No terceiro campo, o nome do dia começa com maiúscula (`Sáb`). Os três dias são ontem, hoje e amanhã
  (usar `Calendar.date(byAdding: .day, …)`, não somar 86400 s, por causa do horário de verão).
- Exemplo (quarta, 2 de dezembro de 2026, 09:05): `T\t09:05\tqua, 2 dez\tTer 1|Qua 2|Qui 3`.

## 7. Spotify e capa

### Leitura (a cada 2 s, e na hora quando o Spotify avisar)

1. Só consultar se o Spotify estiver rodando:
   `NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client")` não vazio.
   **Nunca** mandar Apple Event com ele fechado: isso abre o Spotify.
2. Ouvir `DistributedNotificationCenter.default()` → `com.spotify.client.PlaybackStateChanged` para reagir
   na hora a play/pause/troca de faixa. Ao receber, refazer a consulta abaixo. A consulta a cada 2 s continua
   (é a garantia).
3. Consulta por `NSAppleScript`, compilado uma vez e executado sempre no main thread:

   ```applescript
   tell application id "com.spotify.client"
       set st to (player state as text)
       if st is "stopped" then return {st, "", "", "", ""}
       set t to current track
       return {st, name of t, artist of t, album of t, artwork url of t}
   end tell
   ```

   Ler o resultado como lista: `descriptor.atIndex(1...5)?.stringValue`. Estados: `playing`, `paused` e
   `stopped`; qualquer outro vira `stopped`.
4. Erro `-1743` (sem permissão de Automação): marcar a permissão como negada no menu, mandar `stopped` e não
   insistir a cada 2 s (tentar de novo a cada 60 s ou quando o usuário clicar em "Verificar permissões").
5. URL da capa: se começar com `https://open.spotify.com/image/`, trocar por `https://i.scdn.co/image/` +
   último segmento. Se não começar com `http`, a capa fica vazia (arquivo local, podcast sem capa).
6. **id da capa** = os 10 primeiros caracteres do SHA-1 em hexadecimal minúsculo da URL (bytes UTF-8)
   (`CryptoKit.Insecure.SHA1`). Quando o id muda, esquecer a URL e os pixels da capa anterior (só a faixa atual
   fica guardada).
7. Montar a linha `M` (seção 4). Se ela for diferente da última, mandar na hora e registrar
   `spotify: estado | título - artista`. Reenviar a última linha `M` a cada 2 s de qualquer forma (a placa
   pode ter reiniciado).

### Botões

`C\ttoggle` → `playpause`, `C\tprev` → `previous track`, `C\tnext` → `next track`, cada um pelo mesmo
`tell application id "com.spotify.client"`. Com o Spotify fechado: só registrar "botão: x (Spotify fechado)".
Depois de um botão, refazer a consulta em ~300 ms para a tela atualizar logo.

### Capa: atender `R\tid\toffset`

1. Se `id` não for o da faixa atual: registrar "gadget pediu a capa id (não é a faixa atual)" e ignorar.
2. Cada pedido incrementa uma geração do envio daquela capa; um envio mais antigo para assim que vê que a
   geração mudou ou que a faixa mudou.
3. Pixels (uma vez por capa, guardados até a faixa mudar):
   - Baixar a URL com `URLSession` (timeout 15 s).
   - Equivalente a `ImageOps.fit(img, (240, 240), LANCZOS)`: escalar para **cobrir** 240×240 mantendo a
     proporção e cortar o centro. Usar `CGContext` 240×240 RGBA8, `interpolationQuality = .high`.
   - Converter cada pixel para RGB565 **little-endian**: `v = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)`;
     bytes `[v & 0xFF, v >> 8]`. Total: 240 × 240 × 2 = **115 200 bytes**, linha por linha, de cima para baixo.
4. Mandar de `start = offset − offset % 600` até o fim, em pedaços de **600 bytes**:
   `A\t{id}\t{off}\t{base64 padrão com "=" dos 600 bytes}` (o último pedaço tem 0 bytes a menos; 115200 é
   múltiplo de 600, então todos têm 600). São 192 pedaços.
5. Ritmo:
   - **USB**: 100 ms entre pedaços (~8 KB/s, abaixo dos 11,5 KB/s de 115200 baud, para sobrar espaço para as
     outras linhas). Uns 20 s por capa.
   - **BLE**: os pedaços vão para a fila "bulk" (seção 10). O enviador espera enquanto houver **4 ou mais**
     pedaços nessa fila. Uns 40 s por capa.
6. No fim, registrar `capa enviada: id por USB|Bluetooth em N s`. Falha no download: registrar e desistir (a
   placa pede de novo quando precisar).

## 8. Notificações do macOS (banco do Centro de Notificações)

Não existe API pública para ler notificações de outros apps. O app lê o banco SQLite do `usernoted`.

### Formato conferido neste Mac (macOS 15.7.2, `dbinfo.version = 19`)

- Arquivo: `~/Library/Group Containers/group.com.apple.usernoted/db2/db` (modo WAL: há `db-wal` e `db-shm`).
- Tabelas: `app`, `record`, `categories`, `delivered`, `displayed`, `requests`, `snoozed`, `dbinfo`.
- `app(app_id INTEGER PRIMARY KEY, identifier VARCHAR, badge INTEGER NULL)`: `identifier` é o bundle id.
- `record(rec_id INTEGER PRIMARY KEY, app_id INTEGER, uuid BLOB, data BLOB, request_date REAL,
  request_last_date REAL, delivered_date REAL, presented Bool, style INTEGER, snooze_fire_date REAL)`.
- `record.data` é um **plist binário** (`bplist00`). Chaves usadas:
  - `app`: bundle id (string)
  - `date`: data, em segundos desde 2001-01-01 (`Date(timeIntervalSinceReferenceDate:)`)
  - `req` (dicionário): `titl` (título), `subt` (subtítulo, opcional), `body` (corpo, opcional)
- Datas `delivered_date` e `request_date` também estão em segundos desde 2001-01-01.
- Notificações que o usuário limpa **somem** da tabela `record`. Ela fica pequena.

### Algoritmo

1. Abrir com `sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)`. **Não** usar `immutable=1` (ignoraria o
   WAL e as notificações novas). Manter aberto; se der erro, fechar e reabrir na próxima rodada.
2. Ao iniciar: ler os `uuid` de todos os registros que já existem e marcá-los como vistos (não reenviar
   notificações antigas ao abrir o app).
3. A cada **1 s** (ou quando o `db-wal` mudar, por `DispatchSource.makeFileSystemObjectSource`, com a
   consulta de 1 s como garantia):

   ```sql
   SELECT r.uuid, r.data, r.delivered_date, a.identifier
   FROM record r LEFT JOIN app a ON a.app_id = r.app_id
   ORDER BY r.rec_id DESC LIMIT 50
   ```

   Para cada linha cujo `uuid` não foi visto (do mais antigo para o mais novo): marcar como visto e mandar.
   **Não usar só `rec_id > último`**: sem AUTOINCREMENT, o SQLite reaproveita o maior `rec_id` quando a última
   linha é apagada, e notificações seriam perdidas. Guardar até 500 uuids vistos.
4. Decodificar `data` com `PropertyListSerialization`. Montar:
   - `app`: nome do app pelo bundle id (`NSWorkspace.shared.urlForApplication(withBundleIdentifier:)` →
     `FileManager.default.displayName(atPath:)` sem `.app`). Se não achar, usar o próprio bundle id.
     Guardar em cache.
   - `título`: `req.titl`; se estiver vazio, o nome do app.
   - `corpo`: `req.subt` e `req.body` juntos com " — " quando os dois existem; senão o que existir.
   - `hh:mm`: de `delivered_date` (ou `date` do plist), no fuso local.
5. Linha: `N\t{hh:mm}\t{clean(app,40)}\t{clean(título,120)}\t{clean(corpo,220)}`. Registrar
   `notificação: app | título`.
6. Ignorar notificações do próprio app (`com.lumedesk.mac`) e de bundle ids na lista de ignorados das
   configurações (padrão: `com.apple.controlcenter.notifications.focus`, que avisa troca de Foco).

### Permissão

Exige **Acesso Total ao Disco** para o `Lume Desk.app`. Se abrir ou ler o banco falhar com erro de autorização
(`SQLITE_CANTOPEN`, `SQLITE_AUTH` ou `SQLITE_PERM`), o menu mostra "Notificações: sem Acesso Total ao Disco" e um
botão que abre `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`. Tentar de novo a cada
30 s (a permissão costuma valer sem reiniciar o app; se não valer, o README manda reabrir o app).

### Se o formato mudar numa atualização do macOS

Ler `dbinfo.version` ao abrir. Se não for 19, registrar um aviso com a versão encontrada e tentar assim mesmo.
Se faltarem colunas ou chaves, desligar só as notificações (o resto do app continua) e mostrar no menu
"Notificações: formato do banco desconhecido (versão N)".

## 9. Tempo (Open-Meteo)

- Cidade `BRASÍLIA` (maiúsculas), lat −15.79, lon −47.88, fuso `America/Sao_Paulo`. Configurável no futuro,
  fixo na v1.
- URL (sem chave):
  `https://api.open-meteo.com/v1/forecast?latitude=-15.79&longitude=-47.88&current=temperature_2m,weather_code,is_day&hourly=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=America%2FSao_Paulo&forecast_days=2`
- Buscar ao iniciar e a cada **30 min**; se falhar, de novo em **5 min**, mantendo a última previsão boa.
  Depois de cada busca, mandar as 7 linhas na hora; também reenviá-las a cada 10 s (5 rodadas de 2 s).
- Linha `W\t{CIDADE}\t{round(temp)}°\t{tipo}\t{texto}\tmáx {round(max)}° · mín {round(min)}° · chuva {prob}%`
  com `current.*` e o índice 0 de `daily.*`. `prob` é o inteiro como vem.
- Linhas `H`: as 6 horas a partir da primeira em `hourly.time` **maior** que a hora atual com os minutos zerados
  (`current.time` com minuto 0). `H\t{col}\t{hora}h\t{tipo}\t{round(temp)}°`, hora sem zero à esquerda (`7h`, `14h`).
- Os horários do Open-Meteo vêm sem fuso (`2026-12-03T19:00`), no fuso pedido: interpretar como
  `America/Sao_Paulo`.
- `round()`: o host Linux usa o `round()` do Python (arredonda .5 para o par). Usar
  `.rounded(.toNearestOrEven)` para dar o mesmo resultado.
- Tabela de códigos WMO → (tipo, texto):

| Código | Tipo | Texto |
|---|---|---|
| 0 | sol | Céu limpo |
| 1 | parcial | Poucas nuvens |
| 2 | parcial | Parcialmente nublado |
| 3 | nublado | Nublado |
| 45, 48 | nublado | Neblina |
| 51 / 53 / 55 | chuva | Garoa fraca / Garoa / Garoa forte |
| 56, 57 | chuva | Garoa congelante |
| 61 / 63 / 65 | chuva | Chuva fraca / Chuva / Chuva forte |
| 66, 67 | chuva | Chuva congelante |
| 71 / 73 / 75 | neve | Neve fraca / Neve / Neve forte |
| 77 | neve | Granizo fino |
| 80, 81 | chuva | Pancadas de chuva |
| 82 | chuva | Pancadas fortes |
| 85, 86 | neve | Pancadas de neve |
| 95 | tempestade | Trovoadas |
| 96, 99 | tempestade | Trovoadas com granizo |
| qualquer outro | nublado | Nublado |

  À noite (`is_day = 0`), tipo `sol` ou `parcial` vira `noite`; e o código 0 à noite tem o texto `Noite limpa`.
  Os tipos válidos para o firmware são: `sol`, `parcial`, `nublado`, `chuva`, `neve`, `tempestade` e `noite`.

## 10. Bluetooth LE (CoreBluetooth)

### O gadget

- Anuncia o nome **`Lume Desk`** (no pacote de anúncio) e o serviço UUID **`6E400001-B5A3-F393-E0A9-E50E24DCCA9E`**
  (na **resposta de varredura**, não no anúncio).
- RX (o Mac escreve): `6E400002-B5A3-F393-E0A9-E50E24DCCA9E`. Aceita escrita com e sem resposta, mas **exige
  ligação criptografada e autenticada** (MITM).
- TX (o gadget notifica): `6E400003-B5A3-F393-E0A9-E50E24DCCA9E`. Notify, sem exigência de criptografia.
- Pareamento com passkey: **o gadget mostra um PIN de 6 dígitos na tela, o Mac digita**. O macOS mostra o
  diálogo do sistema pedindo o código quando o app escreve no RX sem estar pareado. Não há código de
  pareamento no app: só provocar a escrita e esperar.
- O firmware guarda até 3 vínculos (padrão do NimBLE: `CONFIG_BT_NIMBLE_MAX_BONDS` não foi alterado), então
  parear o Mac **não** apaga o vínculo do notebook Linux. Mas só aceita **uma conexão por vez**: se o notebook
  Linux estiver conectado por BLE, o Mac não consegue conectar (e vice-versa).
- MTU preferido do firmware: 256. O buffer de cada escrita no firmware é de 512 bytes.

### Conexão

1. `CBCentralManager` criado no início, com a fila `linkQueue`.
2. Se `UserDefaults["bleIdentifier"]` existir: `retrievePeripherals(withIdentifiers:)` e `connect`. No
   CoreBluetooth um `connect` pendente não expira: o macOS conecta sozinho quando o gadget aparece. É assim que
   o app reconecta depois de o gadget sair de alcance ou reiniciar.
3. Sem identificador salvo (ou o usuário escolheu "Parear Bluetooth…"): `scanForPeripherals(withServices: nil,
   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])` e aceitar o primeiro com
   `advertisementData[CBAdvertisementDataLocalNameKey] == "Lume Desk"` ou nome do periférico igual, ou com o
   serviço em `CBAdvertisementDataServiceUUIDsKey`. Parar a varredura, salvar `peripheral.identifier` e conectar.
   Desistir da varredura em 60 s e avisar no menu.
4. Depois de conectar: `discoverServices([SVC])` → `discoverCharacteristics([RX, TX])` →
   `setNotifyValue(true, for: TX)`. Pronto (`ready = true`) quando o notify estiver ativo.
5. Ao desconectar: `ready = false`, limpar as filas e o buffer de entrada e, **se o USB não estiver aberto**,
   chamar `connect` de novo.
6. `centralManagerDidUpdateState` com `.poweredOff`: registrar "bluetooth do Mac desligado" uma vez e marcar
   como sem ligação sem fio. `.unauthorized`: mostrar no menu "Bluetooth: sem permissão" e um botão para
   `x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth`.
7. Menu "Esquecer gadget": apagar `bleIdentifier`, desconectar. O README explica que, para parear do zero, também
   é preciso remover o "Lume Desk" em Ajustes do Sistema > Bluetooth.

### Escrita (igual ao Linux, que foi corrigido por causa de travamentos)

- Duas filas:
  - `queue`: linhas que mudam a tela (tudo que não é `A`). Sempre têm prioridade. No máximo 200; passando
    disso, descartar as mais antigas.
  - `bulk`: pedaços da capa (`A`). Só saem com `queue` vazia. Se chegar um pedaço de outra capa (outro id),
    esvaziar `bulk` antes.
- Uma linha é cortada em pedaços de `n = peripheral.maximumWriteValueLength(for: .withoutResponse)` bytes
  (= MTU − 3; mínimo 20). Uma linha nunca é intercalada com outra.
- Escrever **com resposta** (`.withResponse`), **uma escrita por vez**: o próximo pedaço só sai em
  `didWriteValueFor`. Escrita com resposta garante que o macOS pede o pareamento e criptografa.
  Não usar pedaços maiores que `maximumWriteValueLength(for: .withoutResponse)`, para não cair em escrita longa
  (prepare/execute write), que não foi testada com este firmware.
- `didWriteValueFor` com erro:
  - `CBATTError.insufficientAuthentication` ou `.insufficientEncryption`: o pareamento está em andamento (o
    diálogo do PIN está na tela). Repetir o mesmo pedaço a cada 1 s, até 90 s.
  - Outros erros: registrar e desconectar (`cancelPeripheralConnection`); a reconexão cuida do resto.
- `bulkCount` exposto para o enviador da capa (seção 7).

### Recebendo

`didUpdateValueFor` do TX: juntar ao buffer BLE, separar por `\n`, e tratar cada linha como as da serial (seção 4).

## 11. Cabo USB (CH340, serial)

- O macOS 15 tem driver nativo para o CH340 (USB `1a86:7523`). A porta aparece como `/dev/cu.usbserial-*`
  (driver da Apple) ou `/dev/cu.wchusbserial*` (driver da WCH, se instalado).
- Achar a porta pelo IOKit: `IOServiceMatching(kIOSerialBSDServiceValue)` com `kIOSerialBSDTypeKey =
  kIOSerialBSDAllTypes`, subir na árvore (`IORegistryEntrySearchCFProperty` com
  `kIORegistryIterateRecursively | kIORegistryIterateParents`) procurando `idVendor == 0x1a86` e usar
  `kIOCalloutDeviceKey` (o caminho `/dev/cu.*`). Se não achar pelo IOKit, aceitar o primeiro
  `/dev/cu.usbserial*` ou `/dev/cu.wchusbserial*`. A configuração `serialPort` (UserDefaults) força um caminho.
  **Nunca usar `/dev/tty.*`** (bloqueia esperando o sinal DCD).
- Abrir: `open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)`, depois `termios` cru:
  `c_iflag = 0`, `c_oflag = 0`, `c_lflag = 0`, `c_cflag = CS8 | CREAD | CLOCAL` (sem `HUPCL`, sem paridade,
  1 stop bit), `cfsetispeed/cfsetospeed(B115200)`, `tcsetattr(TCSANOW)`. Manter `O_NONBLOCK`.
  Opcional: `ioctl(fd, TIOCEXCL)` para acesso exclusivo.
- **DTR/RTS no macOS (conferido em 2026-12-03 com a placa):** ao abrir, o macOS liga DTR e RTS juntos e a placa
  **não** reinicia (nenhum byte chega, a placa continua rodando). Soltar os dois (`TIOCMBIC` com
  `TIOCM_DTR | TIOCM_RTS`) também não reinicia. Um pulso só de RTS (DTR desligado, RTS ligado por 150 ms, depois
  RTS desligado) **reinicia** a placa normalmente (log `rst:0x1 (POWERON),boot:0x18 (SPI_FAST_FLASH_BOOT)`).
  Diferente do Linux, aqui abrir a porta não reinicia a placa. Mesmo assim a porta fica aberta o tempo todo.
  Depois de abrir, o app solta DTR e RTS (`TIOCMBIC`) para deixar as duas linhas num estado conhecido, e
  **nunca** liga só o DTR (isso segura o GPIO0 e pode deixar a placa no modo de gravação no próximo reset).
  Opcional: um item de menu "Reiniciar gadget" que faz o pulso de RTS.
- Leitura: `DispatchSource.makeReadSource(fileDescriptor:queue: linkQueue)`, `read` até `EAGAIN`, mandar os bytes
  ao separador de linhas (ou ao receptor do print, seção 12). `read` retornando 0 ou erro `ENXIO`/`EIO` (cabo
  tirado): fechar a porta, registrar `serial perdida: motivo`, voltar ao BLE.
- Escrita: `write` em laço; com `EAGAIN` (buffer cheio), esperar com `poll(POLLOUT)` até 2 s; se estourar,
  fechar a porta (erro "timeout escrevendo na serial").
- Registrar `serial aberta: /dev/cu.…` quando abrir.
- Antes de gravar firmware, o app tem que soltar a porta: item de menu "Pausar (soltar a porta serial)".

## 12. Print da tela e troca de página (testes)

- Menu "Capturar tela do gadget" (só com USB): mandar `X` e esperar até 5 s pelo cabeçalho. O gadget responde, no
  meio das linhas de log, `\nSNAP 480 480\n` seguido de 480 × 480 × 2 = 460 800 bytes de RGB565 little-endian
  crus (sem CRC). Enquanto o print chega (~40 s a 115200 baud), os bytes vão para o receptor do print, e não para
  o separador de linhas; o que veio antes do cabeçalho segue para o separador. `SNAP 0 0`: o gadget não conseguiu
  copiar a tela.
- Salvar como PNG em `~/Pictures/Lume Desk/snap-AAAAMMDD-HHMMSS.png` (converter RGB565 para RGBA8 com
  `r = (v >> 11) << 3 | (v >> 13)`, `g = ((v >> 5) & 0x3F) << 2 | ((v >> 9) & 3)`, `b = (v & 0x1F) << 3 | ((v >> 2) & 7)`)
  e mostrar no Finder. Também aceitar `SIGUSR1` (`DispatchSource.makeSignalSource`) como atalho, como no Linux.
- Durante o print a placa não lê o que chega; o app pode continuar mandando (as linhas se perdem e o reenvio cobre).
- Menu "Próxima página": `P\t{(página + 1) % 3}`. Também por `SIGUSR2`.

## 13. Testes automáticos (XCTest, sem hardware)

Vetores calculados com o código Python do host Linux:

| Corpo | CRC |
|---|---|
| `S\t12\t48\t63` | `d7` |
| `C\ttoggle` | `e6` |
| `R\t0a1b2c3d4e\t1200` | `7c` |
| `T\t09:05\tqua, 2 dez\tTer 1\|Qua 2\|Qui 3` | `9a` |
| `N\t19:20\tMensagens\tAna\tChego às 8 — ok?` | `db` |
| (vazio) | `00` |

- `encode("C\ttoggle")` == bytes de `"C\ttoggle\t~e6\n"`.
- `decode("C\ttoggle\t~e6")` == `"C\ttoggle"`; `decode("C\ttoggle\t~e7")` == nil; `decode("C\ttoggle")` == nil.
- id da capa: `https://i.scdn.co/image/ab67616d0000b273e8b066f70c206551210d902b` → `2d30c1710c`.
- RGB565 LE: (255,0,0) → `00 f8`; (0,255,0) → `e0 07`; (0,0,255) → `1f 00`; (255,255,255) → `ff ff`;
  (18,52,86) → `aa 11`.
- `clean("<b>Oi</b>\tmundo\n&amp; tal", 100)` == `"Oi mundo & tal"`; `clean(String(repeating: "a", count: 50), 40)`
  == 39 × "a" + "…".
- Relógio com data fixa (quarta, 2/12/2026 09:05) == `T\t09:05\tqua, 2 dez\tTer 1|Qua 2|Qui 3`; virada de mês
  (1/1/2027, sexta) == `…\tsex, 1 jan\tQui 31|Sex 1|Sáb 2`.
- Tempo: decodificar um JSON de exemplo do Open-Meteo (salvar em `Tests/Fixtures/openmeteo.json`) e conferir as 7
  linhas, inclusive `noite` e `Noite limpa`.
- Notificações: um banco SQLite de teste criado no próprio teste com as tabelas `app` e `record` e um plist com
  `app`, `date` e `req.{titl,subt,body}`; conferir a linha `N`, o "não reenviar o que já existia" e o caso do
  `rec_id` reaproveitado.
- Separador de linhas: bytes chegando em pedaços quebrados no meio de um caractere UTF-8 de vários bytes.
- Receptor do print: cabeçalho no meio de um pedaço, linhas de log antes dele.

## 14. Barra de menus

Ícone de modelo (SF Symbol `display` ou similar) com um ponto: verde (USB), azul (Bluetooth), cinza (desconectado).
Itens:

```
Lume Desk — USB (/dev/cu.usbserial-1420)        ← ou "Bluetooth" / "Desconectado"
♫ Título — Artista                               ← ou "Spotify fechado"
Tempo: 31° Parcialmente nublado (19:12)
─────────
Permissões ▸  Bluetooth: ok | Automação (Spotify): ok | Notificações (Acesso Total ao Disco): falta [Abrir Ajustes]
Parear Bluetooth…
Esquecer gadget
─────────
Próxima página
Capturar tela do gadget
Enviar teste
Pausar (soltar a porta serial)
─────────
Iniciar com o Mac  ✓                             ← SMAppService.mainApp.register()/unregister()
Abrir log
Sair
```

"Enviar teste" manda as mesmas linhas do `--test` do Linux:
`N\t{hh:mm}\tLume Desk\tTeste\tSe você está lendo isto, a ligação funciona. Acentuação: ção, é, ü.`,
`M\tplaying\tMúsica de teste\tLume Desk` e a linha `S` atual.

Opções de linha de comando (rodando o binário de dentro do `.app`), para testes sem clicar:
`--test` (manda o teste pelo USB e sai), `--log-stdout` (log também no terminal).

## 15. Início automático

`SMAppService.mainApp.register()` (macOS 13+), ligado por padrão na primeira execução e controlado pelo menu.
Não usar LaunchAgent: o app aberto pelo login é um app normal, e os pedidos de permissão aparecem e ficam presos
ao `Lume Desk.app`. Não precisa reiniciar sozinho quando cai: se cair, registrar no log; `KeepAlive` fica para
uma versão futura, se precisar.

## 16. Log

`os.Logger(subsystem: "com.lumedesk.mac", category: …)` e, ao mesmo tempo, um arquivo
`~/Library/Logs/LumeDesk/lume-desk.log` com linhas `HH:MM:SS mensagem` (girar ao passar de 5 MB, guardando um
`.1`). Mensagens em português, as mesmas do host Linux quando houver equivalente: `serial aberta`,
`serial perdida`, `bluetooth conectado (MTU n)`, `bluetooth desconectado`, `spotify: …`, `notificação: …`,
`capa: id N bytes`, `capa enviada: …`, `tempo: …`, `botão: …`, `gadget: …` (logs de erro da placa),
`gadget: linha corrompida descartada`. **Nunca registrar o corpo das notificações** no log (só app e título).

## 17. Ordem sugerida de construção (cada etapa testável)

0. **Gravar o firmware do Lume Desk na placa nova** (é uma placa nova do mesmo modelo, com outro programa de
   fábrica; o usuário autorizou apagar, **não precisa de backup**).
   - O Homebrew neste Mac Intel (Tier 3) **não tem pacotes prontos**: `brew install docker` e
     `brew install esptool` falham com "no bottle available". Não compilar do código-fonte.
   - esptool: `python3 -m venv ~/.local/venvs/esptool && ~/.local/venvs/esptool/bin/pip install 'esptool<5'`
     (o Python do sistema é 3.9; o esptool 5 pede 3.10+). Com o 4.x o comando é `esptool.py … write_flash`.
   - Docker: o Colima já está instalado (perfil `default`, x86_64, parado). Falta só o cliente `docker`: baixar o
     binário estático de `https://download.docker.com/mac/static/stable/x86_64/` e pôr em `~/.local/bin`.
     Depois, `colima start --cpu 4 --memory 6`.
   - Antes de compilar, conferir o chip: `esptool.py --port /dev/cu.usbserial-1460 flash_id` deve mostrar
     ESP32-S3 com flash de 16 MB (e PSRAM). Se for diferente, parar e avisar o usuário.
   - Compilar (imagem amd64, roda nativa neste Mac):
     `docker run --rm -v ~/Dev/lume-desk:/workspace/lume-desk -w /workspace/lume-desk/firmware espressif/idf:release-v6.1 idf.py build`
   - Gravar: `esptool.py --port /dev/cu.usbserial-1460 --baud 115200 erase_flash` e, em `firmware/build`,
     `esptool.py --port /dev/cu.usbserial-1460 --baud 115200 write_flash @flash_args`. **Sempre 115200.**
   - Aceite: depois do reset, a tela mostra as páginas do Lume Desk, e mandar
     `M\tplaying\tTeste\tLUME DESK\tÁlbum\t0123456789` (com o CRC) faz a placa responder `R\t0123456789\t0`.
   - Se a placa nova tiver tela ou touch diferentes (tela preta ou imagem errada com o firmware gravado), parar
     e avisar o usuário: o firmware não é para ser alterado nesta tarefa.

1. **Pacote e protocolo**: `Package.swift`, `LineCodec`, `Clean`, `Messages`, testes da seção 13 passando
   (`swift test`).
2. **App mínimo + USB**: barra de menus, `SerialLink`, linhas `S` e `T` a cada 2 s. Aceite: medidores e relógio
   corretos no gadget pelo cabo; tirar e pôr o cabo reconecta sozinho.
3. **Spotify + botões + capa pelo USB**. Aceite: título, artista e capa aparecem; ⏮ ⏯ ⏭ funcionam; trocar de
   faixa no meio do envio da capa manda a capa nova.
4. **Tempo**. Aceite: card do tempo de Brasília igual ao do notebook Linux no mesmo horário.
5. **Notificações**. Aceite: uma notificação do Mensagens/Mail/Calendário aparece no gadget em até 2 s; abrir o
   app não reenvia as antigas.
6. **Bluetooth**. Aceite: sem cabo, "Parear Bluetooth…" mostra o diálogo do macOS, o PIN da tela do gadget
   funciona, e tudo das etapas 2–5 funciona sem fio (capa em ~40 s sem travar o título e os medidores); ligar o
   cabo passa para USB e solta o BLE; tirar o cabo volta para o BLE.
7. **Empacotamento**: `scripts/build-app.sh`, assinatura estável, `install.sh`, início automático, menu de
   permissões, README. Aceite: depois de reiniciar o Mac, o app abre sozinho e tudo funciona sem pedir
   permissão de novo; recompilar e reinstalar não perde as permissões (com o certificado `Lume Desk Local`).
8. **Print e página**. Aceite: "Capturar tela do gadget" gera um PNG 480×480 correto (a imagem está girada 90° em
   relação à placa em pé; isso é esperado).

## 18. Fora do escopo da v1

- Mudar o firmware.
- Outros players além do Spotify (Apple Music etc.).
- Cidade do tempo configurável pela interface.
- Mais de um gadget.
- Coordenar com o notebook Linux quando os dois estiverem por perto (os dois hosts disputariam a placa; o usuário
  vai usar um de cada vez).

## 19. Regras do repositório

- Não editar `host/` nem `firmware/`. Todo código novo fica em `mac/` (e esta especificação em `docs/`).
- Commit e push só quando o usuário pedir.
- Não guardar segredos no repositório. Os backups da placa (`~/Backups/esp32-4848s040_*`, `~/Dev/esp32-backup/`)
  têm a senha do Wi-Fi: não copiar para o repositório.
- `.gitignore` de `mac/`: `.build/`, `*.app`, `.swiftpm/`.
