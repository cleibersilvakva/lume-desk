# notif-gadget

Mostra no **Guition ESP32-4848S040** (tela 4" 480×480) as notificações deste notebook, três medidores (CPU, RAM e disco) e a música do Spotify, com botões ⏮ ⏯ ⏭ que controlam o Spotify.
A ligação é pelo cabo USB (CH340, serial 115200) quando o gadget está ligado neste notebook; sem o cabo, por Bluetooth LE (pareamento com PIN, uma vez).

- `firmware/` — ESP-IDF 6.1 + LVGL 9.5. Tela e touch copiados de `~/Dev/otiena/firmware/4848s040` (`board.c`, `st7701_init.h`).
- `host/notif_gadget.py` — captura `org.freedesktop.Notifications.Notify` no D-Bus da sessão (todas as notificações do Cinnamon) e lê `/proc/stat`, `/proc/meminfo` e `statvfs("/")`. Só usa o Python do sistema (`python3-gi`).

Bluetooth: o gadget anuncia `notif-gadget` com um serviço no formato Nordic UART (`6e400001-…`); o notebook escreve em RX (`…0002`, exige ligação criptografada e autenticada) e recebe os botões em TX (`…0003`, notify). Pareamento por passkey (o gadget mostra, o notebook digita), vínculo guardado na NVS. Com o adaptador BT 4.0 do notebook o pareamento é LE Legacy.

Protocolo (uma linha por mensagem, campos separados por TAB): `S cpu ram disco` e `M playing|paused|stopped música artista` a cada 2 s, `N hh:mm app título corpo` a cada notificação. Do gadget para o notebook: `C prev|toggle|next` (botões), repassado ao Spotify por MPRIS (`org.mpris.MediaPlayer2.spotify`).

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
```

O firmware deste projeto não tem backup binário: recompile a partir do código.

## Voltar ao firmware anterior (Otiena / LuVinyl)

Backup completo da flash em `~/Backups/esp32-4848s040_2026-12-02/flash_full_16MB.bin`:

```bash
esptool --port /dev/ttyUSB0 --baud 115200 write-flash 0 ~/Backups/esp32-4848s040_2026-12-02/flash_full_16MB.bin
```
