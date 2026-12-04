# Lume Desk para macOS

App nativo em Swift para barra de menus do macOS (13+, **Intel e Apple Silicon M1/M2/M3/M4**) que alimenta o gadget **Guition ESP32-4848S040** por cabo USB (CH340) ou Bluetooth LE, sem dependências de terceiros e sem precisar do Xcode (compila apenas com as Command Line Tools).

## Guia rápido — instalar em um Mac novo (ex.: Mac M3)

Passo a passo pronto para rodar do zero em outro Mac (compila nativo `arm64` no Apple Silicon ou `x86_64` no Intel):

```bash
# 1. Garantir Command Line Tools (pule se já tiver Xcode ou CLT instalado)
xcode-select --install

# 2. Clonar o repositório (via gh CLI ou git)
gh repo clone cleibersilvakva/lume-desk ~/Dev/lume-desk
# ou: git clone https://github.com/cleibersilvakva/lume-desk.git ~/Dev/lume-desk

# 3. (Opcional, mas recomendado antes do passo 4)
#    Crie uma única vez o certificado "Lume Desk Local" no Acesso às Chaves (instruções abaixo)
#    para o macOS não esquecer as permissões quando você recompilar no futuro.

# 4. Rodar testes e instalar em /Applications/Lume Desk.app
cd ~/Dev/lume-desk/mac
./scripts/test.sh
./scripts/install.sh
```

Depois que o app abrir na barra de menus:

1. **Conceda as permissões** (também acessíveis pelo submenu **Permissões** na barra de menus):
   - **Bluetooth:** aceite o diálogo do sistema (*Ajustes do Sistema > Privacidade e Segurança > Bluetooth*).
   - **Automação (Mídia):** aceite os diálogos quando Spotify, Apple Music, VLC ou Chrome/Safari estiverem tocando (*Privacidade e Segurança > Automação > Lume Desk*).
   - **Acesso Total ao Disco (Notificações):** adicione `/Applications/Lume Desk.app` em *Privacidade e Segurança > Acesso Total ao Disco* e **feche e reabra o app** se as notificações não aparecerem de imediato.
   - **Acessibilidade (opcional — botões ⏮ ⏯ ⏭ no YouTube/navegador):** habilite `/Applications/Lume Desk.app` em *Privacidade e Segurança > Acessibilidade*.
2. **Pareie o Bluetooth LE (uma vez):**
   - Deixe o outro Mac (ou notebook Linux) desconectado/pausado para liberar a conexão BLE única da placa (o gadget guarda até **3 pareamentos** ao mesmo tempo, mas só aceita **1 conectado por vez**).
   - Ligue o gadget numa fonte USB (sem cabo de dados no Mac) e clique em **Parear Bluetooth…** no menu do app.
   - Digite na janela do macOS o PIN de 6 dígitos exibido na tela do gadget.
3. **Se usar Microsoft Teams:** no app do Teams vá em *Configurações > Notificações e atividade > Estilo de notificação* e escolha **Mac** (para passar pela Central de Notificações do macOS).

---

## O que o app faz

- Envia a cada 2 s: CPU, RAM ("Memória usada"), disco (`/System/Volumes/Data`), relógio em português e a mídia em reprodução (**Spotify**, **Apple Music**, **YouTube / YouTube Music** no Chrome/Safari/Brave/Edge/Arc, **VLC** e fallback via CoreAudio para outros apps com áudio ativo).
- Busca a previsão do tempo de Brasília (Open-Meteo) a cada 30 min e reenvia a cada 10 s.
- Monitora novas notificações do macOS (`usernoted`) sem reenviar antigas ao iniciar.
- Baixa/extrai e envia a capa em 240×240 RGB565 (Spotify, capa nativa do Apple Music com fallback iTunes Search, thumbnail do YouTube).
- Controla a reprodução pelos botões ⏮ ⏯ ⏭ do gadget (AppleScript para Spotify/Apple Music/VLC e teclas de mídia HID do macOS para navegadores e demais apps).
- Usa cabo USB quando conectado (liberando o slot BLE da placa) e volta automaticamente para Bluetooth LE ao desconectar o cabo.
- Captura print da tela do gadget (`480×480` PNG em `~/Pictures/Lume Desk/`) e troca de página (menu ou `SIGUSR1`/`SIGUSR2`).

## Certificado local de assinatura (recomendado — fazer uma vez por Mac)

As permissões do macOS (Bluetooth, Automação, Acesso Total ao Disco e Acessibilidade) ficam vinculadas à assinatura do app. Com assinatura ad-hoc (`-`), o macOS esquece as permissões a cada recompilação. Para evitar isso, crie uma vez um certificado local:

1. Abra o **Acesso às Chaves** (*Keychain Access*).
2. No menu superior: **Acesso às Chaves > Assistente de Certificado > Criar um Certificado…**
3. Preencha:
   - **Nome:** `Lume Desk Local`
   - **Tipo de Identidade:** Raiz Autoassinada
   - **Tipo de Certificado:** Assinatura de Código (*Code Signing*)
4. Clique em **Criar** e finalize.

O script `scripts/build-app.sh` usa `Lume Desk Local` por padrão (pode sobrescrever com `SIGN_IDENTITY="..."`). Se o certificado não existir, o script avisa e cai para assinatura ad-hoc. O app deve ficar sempre em `/Applications/Lume Desk.app`.

## Comandos de desenvolvimento

```bash
cd ~/Dev/lume-desk/mac

# Rodar todos os 30 testes automáticos (sem precisar de hardware nem Xcode)
./scripts/test.sh

# Apenas compilar e montar "Lume Desk.app"
./scripts/build-app.sh

# Compilar, instalar em /Applications/Lume Desk.app e abrir
./scripts/install.sh
```

## Bluetooth LE com múltiplos Macs

- O firmware guarda até **3 vínculos BLE** (`CONFIG_BT_NIMBLE_MAX_BONDS=3` na NVS), então parear um segundo Mac não apaga o primeiro nem o notebook Linux.
- Aceita **1 conexão BLE ativa por vez** (`CONFIG_BT_NIMBLE_MAX_CONNECTIONS=1`). Para alternar entre dois Macs já pareados, basta **Pausar** ou **Sair** do Lume Desk no Mac anterior — em segundos o outro Mac reconecta sozinho sem pedir PIN.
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
