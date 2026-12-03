# Lume Desk

Mostra no **Guition ESP32-4848S040** (tela 4" 480×480) as notificações deste notebook, três medidores (CPU, RAM e disco), o relógio, a música do Spotify com a capa do álbum e botões ⏮ ⏯ ⏭ que controlam o Spotify, e, quando não há notificações, a previsão do tempo de Brasília.

Três páginas inspiradas no shot "Wise" (dashboard de analytics): cards bem arredondados em grafite, amarelo e cinza claro, anéis de progresso, barras hachuradas e a capa em destaque — E1 em grade 2×2, E2 com gráficos e E3 com a capa grande. Arrastar para o lado troca de página (passando de 20% da tela ela completa sozinha), em círculo, e a placa lembra a última. A placa fica em pé com o cabo USB por baixo (imagem girada 90°). Fonte Archivo (OFL, `firmware/assets/OFL-archivo.txt`).
A ligação é pelo cabo USB (CH340, serial 115200) quando o gadget está ligado neste notebook; sem o cabo, por Bluetooth LE (pareamento com PIN, uma vez).

- `firmware/` — ESP-IDF 6.1 + LVGL 9.5. Tela e touch copiados de `~/Dev/otiena/firmware/4848s040` (`board.c`, `st7701_init.h`).
- `host/lume_desk.py` — captura `org.freedesktop.Notifications.Notify` no D-Bus da sessão (todas as notificações do Cinnamon) e lê `/proc/stat`, `/proc/meminfo` e `statvfs("/")`. A capa vem do `mpris:artUrl` do Spotify, cortada em quadrado e reduzida a 240×240 (Pillow). Só usa o Python do sistema (`python3-gi`, `python3-pil`).
- `host/weather.py` — previsão do Open-Meteo (sem chave; só as coordenadas de Brasília são enviadas), a cada 30 min.

Bluetooth: o gadget anuncia `Lume Desk` com um serviço no formato Nordic UART (`6e400001-…`); o notebook escreve em RX (`…0002`, exige ligação criptografada e autenticada) e recebe os botões em TX (`…0003`, notify). Pareamento por passkey (o gadget mostra, o notebook digita), vínculo guardado na NVS. Com o adaptador BT 4.0 do notebook o pareamento é LE Legacy.

## Protocolo

Uma linha por mensagem, campos separados por TAB. **Toda linha, nos dois sentidos, termina com `TAB ~xx`**: CRC-8 (polinômio 0x07) dos bytes antes dele, em hexa; linha que não confere é descartada e a placa avisa no log do serviço (`E (link) descartada …`). O link CH340 perde e troca bytes de vez em quando, e sem isso linhas chegavam emendadas.

Do notebook para o gadget:

| Linha | Quando |
|---|---|
| `S cpu ram disco` | a cada 2 s |
| `T hh:mm data dias` | a cada 2 s (a placa não tem relógio); dias = ontem, hoje, amanhã, ex. `Ter 1\|Qua 2\|Qui 3` |
| `M playing\|paused\|stopped título ARTISTA álbum id-da-capa` | a cada 2 s |
| `N hh:mm app título corpo` | a cada notificação |
| `W cidade temp tipo condição detalhe` e `H i hora tipo temp` (i = 0–5) | a cada 10 s |
| `A id offset base64` | pedaços da capa (240×240 RGB565, 600 bytes cada), quando a placa pede |
| `P página` | troca para a página 0–2 deslizando (testes; `SIGUSR2` no serviço manda a próxima) |
| `X` | print da tela (só USB): a placa responde `SNAP 480 480` + RGB565 cru |

Do gadget para o notebook: `C prev|toggle|next` (botões, repassados ao Spotify por MPRIS) e `R id offset` (pede a capa a partir de `offset`: faixa nova, placa reiniciada ou pedaço perdido).

## Compilar e gravar

O serviço do notebook segura a porta serial: antes de gravar, `systemctl --user stop lume-desk`.

```bash
docker run --rm -u $(id -u):$(id -g) -e HOME=/tmp \
  -v ~/Dev/lume-desk:/workspace/lume-desk -w /workspace/lume-desk/firmware \
  espressif/idf:release-v6.1 idf.py build

cd firmware/build && esptool --port /dev/ttyUSB0 --baud 115200 write-flash @flash_args
```

A 460800 ou mais o CH340 desta placa perde bytes: use 115200.

## Programa do notebook

```bash
host/lume_desk.py --pair        # uma vez: pareia por Bluetooth com o PIN mostrado no gadget (rodar num terminal)
host/lume_desk.py --test        # manda uma notificação de teste e os medidores, uma vez
systemctl --user enable --now ~/Dev/lume-desk/host/lume-desk.service
journalctl --user -u lume-desk -f
systemctl --user kill -s USR1 --kill-whom=main lume-desk   # print da tela em ~/.cache/lume-desk-snap.raw (~40 s)
```

O print é pedido pelo serviço porque abrir a porta serial de novo reinicia a placa. Durante o envio (~40 s) a placa não lê o que chega; uma capa a caminho nesse intervalo é pedida de novo depois. O arquivo tem 4 bytes de cabeçalho (largura e altura, big-endian) e os pixels RGB565 little-endian.

O firmware deste projeto não tem backup binário: recompile a partir do código.

## Voltar ao firmware anterior (Otiena / LuVinyl)

Backup completo da flash em `~/Backups/esp32-4848s040_2026-12-02/flash_full_16MB.bin`:

```bash
esptool --port /dev/ttyUSB0 --baud 115200 write-flash 0 ~/Backups/esp32-4848s040_2026-12-02/flash_full_16MB.bin
```
