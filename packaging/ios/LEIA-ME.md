# Arara Music para iPhone e iPad

O app de iOS é o mesmo código do computador (Rust + QML), compilado como
biblioteca estática (`crates/arara-ios`) e ligado ao Qt 6.8 para iOS por um
projeto Xcode (`packaging/ios`).

O que muda no iOS:

- **Músicas**: a pasta padrão é a pasta do próprio app. Ela aparece no app
  **Arquivos** (Neste iPhone › Arara Music) e no Finder do Mac/iTunes no
  Windows (compartilhamento de arquivos). Copie as músicas para lá; o app
  indexa sozinho. Servidores Navidrome/Jellyfin funcionam como no computador.
- **App Música (iTunes/Finder)**: as músicas que você sincroniza com o iPhone
  pelo iTunes (Windows) ou pelo Finder (Mac) aparecem no Arara junto com as
  outras (`musiclibrary.mm` + `arara-core/src/devicelib.rs`). Nada é copiado:
  o player do iOS toca direto pelo endereço `ipod-library://` de cada música.
  Na primeira vez o iPhone pede permissão. Ficam de fora, e são contadas em
  Preferências › Biblioteca, as músicas do **Apple Music** (protegidas pela
  Apple: só o app Música toca) e as que estão **só no iCloud** (baixe no app
  Música para aparecerem). O Arara relê sozinho quando a biblioteca muda.
  Sem arquivo próprio, essas músicas não têm editor de tags que grave no
  arquivo, mixagem por análise, karaokê sem voz nem letra salva ao lado.
- **Tela bloqueada e Central de Controle**: capa, título, tocar/pausar,
  próxima/anterior e arrastar a posição (`nowplaying.mm`), no lugar do MPRIS
  do Linux.
- **Áudio em segundo plano**: continua tocando com a tela bloqueada e com a
  chave de silêncio ligada.
- **Tema claro/escuro** segue o do iPhone.
- **Afinador (aba Estudos)** pede o microfone na primeira vez.

- **Diário**: o app escreve `arara-diario.txt` na pasta dele (app Arquivos ›
  Neste iPhone › Arara Music) com os avisos do Qt/QML, os passos da abertura
  e a pilha se ele fechar sozinho. Mande esse arquivo quando algo der errado.

## Gerar o .ipa

### Pelo GitHub (sem Mac)

1. Abra o repositório no GitHub › **Actions** › **iOS** › **Run workflow**.
2. Quando terminar (uns 20–40 min na primeira vez, depois menos por causa do
   cache), baixe **Arara-Music-iOS** em *Artifacts* no fim da página.

Atenção: num repositório privado cada minuto de Mac conta como 10 minutos da
cota grátis do GitHub Actions (2.000 min/mês no plano grátis).

### Num Mac

```sh
xcode-select --install            # ou o Xcode completo da App Store
rustup target add aarch64-apple-ios
pip3 install aqtinstall
python3 -m aqt install-qt mac desktop 6.8.3 clang_64 -O ~/Qt -m qtmultimedia
python3 -m aqt install-qt mac ios 6.8.3 ios -O ~/Qt -m qtmultimedia
QT_IOS=~/Qt/6.8.3/ios packaging/ios/build.sh
```

O arquivo sai em `dist/Arara-Music-<versão>-iOS.ipa`.

## Instalar no iPhone

O .ipa sai **sem assinatura**: a Apple só deixa instalar apps assinados.
Escolha um caminho:

- **AltStore** ou **Sideloadly** (grátis, com o seu Apple ID comum): eles
  assinam e instalam o .ipa pelo computador. Com conta grátis o app vale por
  7 dias e precisa ser reassinado (o AltStore faz isso sozinho pelo Wi-Fi).
- **Conta Apple Developer** (US$ 99/ano): assine pelo Xcode e instale direto,
  ou mande pelo TestFlight. Vale por 1 ano.
- **Xcode no Mac**: abra `build/ios/xcode/AraraMusic.xcodeproj`, escolha o
  seu time em *Signing & Capabilities* e rode no iPhone ligado no cabo.

## Detalhes técnicos

- `build.sh` compila o Rust com `CXX_QT_EXPORT_DIR` para o cxx-qt exportar
  os inicializadores (`initializers.o` e `plugin_init.o`, que registram o
  módulo QML `io.github.arara` e os `.qrc`) e o Xcode ligá-los ao app.
- O Qt para iOS é estático: `qt_import_qml_plugins` lê os QML de
  `crates/arara-app/qml` (`QT_QML_ROOT_PATH`) para ligar só os plugins usados.
- `main.mm` liga a sessão de áudio (categoria *Playback*) e chama
  `arara_main()` do Rust, que aponta os dados para `Library/` do app.
