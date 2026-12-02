# notif-gadget

Mostra no **Guition ESP32-4848S040** (tela 4" 480×480) as notificações deste notebook, três medidores (CPU, RAM e disco), o relógio, a música do Spotify com a capa do álbum e botões ⏮ ⏯ ⏭ que controlam o Spotify, e, quando não há notificações, a previsão do tempo de Brasília.

Visual inspirado no shot "Skilljet" (Halo Lab) num fundo escuro: painéis grafite, acento verde-limão, títulos em caixa alta, medidores em colunas de pílula (as 7 últimas leituras), o relógio no painel claro, a capa com o artista numa etiqueta sobre o canto e um céu de plasma atrás da previsão. Fonte Archivo (OFL, `firmware/assets/OFL-archivo.txt`).
A ligação é pelo cabo USB (CH340, serial 115200) quando o gadget está ligado neste notebook; sem o cabo, por Bluetooth LE (pareamento com PIN, uma vez).

- `firmware/` — ESP-IDF 6.1 + LVGL 9.5. Tela e touch copiados de `~/Dev/otiena/firmware/4848s040` (`board.c`, `st7701_init.h`).
- `host/notif_gadget.py` — captura `org.freedesktop.Notifications.Notify` no D-Bus da sessão (todas as notificações do Cinnamon) e lê `/proc/stat`, `/proc/meminfo` e `statvfs("/")`. A capa vem do `mpris:artUrl` do Spotify, cortada em quadrado e reduzida a 168×168 (Pillow). Só usa o Python do sistema (`python3-gi`, `python3-pil`).
- `host/weather.py` — previsão do Open-Meteo (sem chave; só as coordenadas de Brasília são enviadas), a cada 30 min.

Bluetooth: o gadget anuncia `notif-gadget` com um serviço no formato Nordic UART (`6e400001-…`); o notebook escreve em RX (`…0002`, exige ligação criptografada e autenticada) e recebe os botões em TX (`…0003`, notify). Pareamento por passkey (o gadget mostra, o notebook digita), vínculo guardado na NVS. Com o adaptador BT 4.0 do notebook o pareamento é LE Legacy.

## Protocolo

Uma linha por mensagem, campos separados por TAB. **Toda linha, nos dois sentidos, termina com `TAB ~xx`**: CRC-8 (polinômio 0x07) dos bytes antes dele, em hexa; linha que não confere é descartada e a placa avisa no log do serviço (`E (link) descartada …`). O link CH340 perde e troca bytes de vez em quando, e sem isso linhas chegavam emendadas.

Do notebook para o gadget:

| Linha | Quando |
|---|---|
| `S cpu ram disco` | a cada 2 s |
| `T hh:mm data` | a cada 2 s (a placa não tem relógio) |
| `M playing\|paused\|stopped título ARTISTA álbum id-da-capa` | a cada 2 s |
| `N hh:mm app título corpo` | a cada notificação |
| `W cidade temp tipo condição detalhe` e `H i hora tipo temp` (i = 0–5) | a cada 10 s |
| `A id offset base64` | pedaços da capa (168×168 RGB565, 600 bytes cada), quando a placa pede |
| `X` | print da tela (só USB): a placa responde `SNAP 480 480` + RGB565 cru |

Do gadget para o notebook: `C prev|toggle|next` (botões, repassados ao Spotify por MPRIS) e `R id offset` (pede a capa a partir de `offset`: faixa nova, placa reiniciada ou pedaço perdido).

## Compilar e gravar

O serviço do notebook segura a porta serial: antes de gravar, `systemctl --user stop notif-gadget`.

```bash
docker run --rm -u $(id -u):$(id -g) -e HOME=/tmp \
  -v ~/Dev/notif-gadget:/workspace/notif-gadget -w /workspace/notif-gadget/firmware \
  espressif/idf:release-v6.1 idf.py build

cd firmware/build && esptool --port /dev/ttyUSB0 --baud 115200 write-flash @flash_args
```

A 460800 ou mais o CH340 desta placa perde bytes: use 115200.

## Programa do notebook

```bash
host/notif_gadget.py --pair        # uma vez: pareia por Bluetooth com o PIN mostrado no gadget (rodar num terminal)
host/notif_gadget.py --test        # manda uma notificação de teste e os medidores, uma vez
systemctl --user enable --now ~/Dev/notif-gadget/host/notif-gadget.service
journalctl --user -u notif-gadget -f
systemctl --user kill -s USR1 --kill-whom=main notif-gadget   # print da tela em ~/.cache/notif-gadget-snap.raw (~40 s)
```

O print é pedido pelo serviço porque abrir a porta serial de novo reinicia a placa. Durante o envio (~40 s) a placa não lê o que chega; uma capa a caminho nesse intervalo é pedida de novo depois. O arquivo tem 4 bytes de cabeçalho (largura e altura, big-endian) e os pixels RGB565 little-endian.

O firmware deste projeto não tem backup binário: recompile a partir do código.

## Voltar ao firmware anterior (Otiena / LuVinyl)

Backup completo da flash em `~/Backups/esp32-4848s040_2026-12-02/flash_full_16MB.bin`:

```bash
esptool --port /dev/ttyUSB0 --baud 115200 write-flash 0 ~/Backups/esp32-4848s040_2026-12-02/flash_full_16MB.bin
```
