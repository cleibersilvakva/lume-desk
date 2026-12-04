# Lume Desk para macOS

App nativo em Swift para barra de menus do macOS (13+) que alimenta o gadget **Guition ESP32-4848S040** por cabo USB (CH340) ou Bluetooth LE, sem dependências de terceiros e sem precisar do Xcode (compila apenas com as Command Line Tools).

## O que o app faz

- Envia a cada 2 s: CPU, RAM ("Memória usada"), disco (`/System/Volumes/Data`), relógio em português e a mídia em reprodução (**Spotify**, **Apple Music**, **YouTube / YouTube Music** no Chrome/Safari/Brave/Edge/Arc, **VLC** e fallback via CoreAudio para outros apps com áudio ativo).
- Busca a previsão do tempo de Brasília (Open-Meteo) a cada 30 min e reenvia a cada 10 s.
- Monitora novas notificações do macOS (`usernoted`) sem reenviar antigas ao iniciar.
- Baixa/extrai e envia a capa em 240×240 RGB565 (Spotify, capa nativa do Apple Music com fallback iTunes Search, thumbnail do YouTube).
- Controla a reprodução pelos botões ⏮ ⏯ ⏭ do gadget (AppleScript para Spotify/Apple Music/VLC e teclas de mídia HID do macOS para navegadores e demais apps).
- Usa cabo USB quando conectado (liberando o slot BLE da placa) e volta automaticamente para Bluetooth LE ao desconectar o cabo.
- Captura print da tela do gadget (`480×480` PNG em `~/Pictures/Lume Desk/`) e troca de página (menu ou `SIGUSR1`/`SIGUSR2`).

## Certificado local de assinatura (recomendado — fazer uma vez)

As permissões do macOS (Bluetooth, Automação e Acesso Total ao Disco) ficam vinculadas à assinatura do app. Com assinatura ad-hoc (`-`), o macOS esquece as permissões a cada recompilação. Para evitar isso, crie uma vez um certificado local:

1. Abra o **Acesso às Chaves** (*Keychain Access*).
2. No menu superior: **Acesso às Chaves > Assistente de Certificado > Criar um Certificado…**
3. Preencha:
   - **Nome:** `Lume Desk Local`
   - **Tipo de Identidade:** Raiz Autoassinada
   - **Tipo de Certificado:** Assinatura de Código (*Code Signing*)
4. Clique em **Criar** e finalize.

O script `scripts/build-app.sh` usa `Lume Desk Local` por padrão (pode sobrescrever com `SIGN_IDENTITY="..."`). Se o certificado não existir, o script avisa e cai para assinatura ad-hoc.

## Compilar, instalar e testar

```bash
cd mac

# Rodar todos os testes automáticos (sem precisar de hardware nem Xcode)
./scripts/test.sh

# Compilar e montar "Lume Desk.app"
./scripts/build-app.sh

# Instalar em /Applications/Lume Desk.app e abrir
./scripts/install.sh
```

O app deve ficar sempre em `/Applications/Lume Desk.app`.

## Permissões do macOS

Na primeira execução (ou pelo submenu **Permissões** na barra de menus):

1. **Bluetooth:** aceite o diálogo do sistema (ou habilite `Lume Desk` em *Ajustes do Sistema > Privacidade e Segurança > Bluetooth*).
2. **Automação (Mídia):** aceite os diálogos quando Spotify, Apple Music, VLC ou o navegador (Chrome/Safari/etc.) estiverem tocando (ou habilite em *Privacidade e Segurança > Automação > Lume Desk*).
3. **Acesso Total ao Disco (Notificações):** adicione `/Applications/Lume Desk.app` em *Ajustes do Sistema > Privacidade e Segurança > Acesso Total ao Disco*. Se as notificações não começarem a aparecer na hora, feche e reabra o app.
4. **Acessibilidade (opcional — botões no YouTube/navegador):** habilite `/Applications/Lume Desk.app` em *Privacidade e Segurança > Acessibilidade* para permitir que os botões ⏮ ⏯ ⏭ enviem teclas de mídia do macOS ao Chrome/Safari/Podcasts/etc.

## Bluetooth LE (pareamento e reconexão)

- Desconecte o cabo USB (com o cabo ligado, o app solta o BLE de propósito para evitar botões duplicados e liberar a conexão única da placa).
- No menu do app, clique em **Parear Bluetooth…**.
- Quando o macOS pedir o PIN, digite o código de 6 dígitos exibido na tela do gadget.
- Para parear do zero novamente: clique em **Esquecer gadget** no menu do app **e** remova **Lume Desk** em *Ajustes do Sistema > Bluetooth*.

## Testes e utilidades pela linha de comando

```bash
# Enviar notificação, música e medidores de teste pelo USB e sair
"/Applications/Lume Desk.app/Contents/MacOS/LumeDesk" --test

# Rodar com log também no terminal (além de ~/Library/Logs/LumeDesk/lume-desk.log)
"/Applications/Lume Desk.app/Contents/MacOS/LumeDesk" --log-stdout

# Atalhos por sinal (com o app rodando)
pkill -USR1 -x LumeDesk   # captura print da tela do gadget (só USB)
pkill -USR2 -x LumeDesk   # avança para a próxima página
```

Antes de gravar firmware na placa, clique em **Pausar (soltar a porta serial)** no menu do app para liberar `/dev/cu.usbserial-*`.
