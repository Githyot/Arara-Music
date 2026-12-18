import QtQuick
import QtQuick.Controls.Basic
import AraraStyle

// Preferences (AdwPreferencesDialog / macOS Settings / Android settings /
// Windows Settings, depending on the look). Reads `prefs` and writes through
// `set(key, value)`; Main applies every change live.
Item {
    id: dlg
    property var prefs: ({})
    property var setFn: null
    property string page: "look"
    signal chooseFolders()
    signal rescan()
    signal rebuildCovers()
    signal resetAll()
    signal clearHistory()
    function set(k, v) { if (setFn) setFn(k, v) }
    function get(k) { return prefs[k] }
    // Animated cover cache and the "download all" progress.
    property int motionFiles: 0
    property real motionBytes: 0
    property int motionDone: 0
    property int motionTotal: 0
    property int motionFound: 0
    property string motionResult: ""
    property bool motionBulk: false     // "Baixar agora" running (not a single album page)
    property var motionAlbums: []
    property bool motionListOpen: false
    signal openAlbum(int id)
    function refreshMotionAlbums() {
        try { motionAlbums = JSON.parse(library.motionAlbumsJson()) } catch (e) { motionAlbums = [] }
    }
    function refreshMotion() {
        try { var m = JSON.parse(library.motionCacheJson()); motionFiles = m.files; motionBytes = m.bytes } catch (e) {}
    }
    Connections {
        target: library
        function onMotionProgress(done, total, found) {
            if (dlg.motionBulk) {
                if (done >= total) dlg.motionBulk = false
                dlg.motionDone = done; dlg.motionTotal = done >= total ? 0 : total; dlg.motionFound = found
                if (total > 0 && done >= total)
                    dlg.motionResult = "Pronto: " + found + " de " + total + (total === 1 ? " álbum procurado tem" : " álbuns procurados têm") + " capa animada"
            }
            if (!dlg.visible) return
            var before = dlg.motionFiles
            dlg.refreshMotion()
            // New covers show up in the open list as they arrive.
            if (dlg.motionListOpen && dlg.motionFiles !== before) dlg.refreshMotionAlbums()
        }
    }
    onVisibleChanged: if (visible) { refreshMotion(); if (motionListOpen) refreshMotionAlbums(); refreshDupes(); refreshMusicApp() }
    // iPhone/iPad: the Music app library (see library.musicAppJson()).
    property var musicApp: ({ access: "unsupported" })
    function refreshMusicApp() { try { musicApp = JSON.parse(library.musicAppJson()) } catch (e) { musicApp = { access: "unsupported" } } }
    function musicAppSummary() {
        var m = musicApp
        if (!get("musiclib")) return "Desligado: as músicas do app Música não aparecem no Arara"
        if (m.access === "ask") return "O iPhone vai pedir permissão para ler a biblioteca"
        if (m.access === "denied" || m.access === "restricted") return "O iPhone não deu permissão para ler a biblioteca"
        if (m.busy) return "Lendo a biblioteca do app Música…"
        if (m.error) return "Não deu para ler: " + m.error
        var l = m.last
        if (!l || l.tracks === undefined) return "Ainda não lido"
        var parts = [l.tracks === 1 ? "1 música no Arara" : l.tracks + " músicas no Arara"]
        if (l.protected > 0) parts.push(l.protected + (l.protected === 1 ? " do Apple Music ficou de fora (protegida)" : " do Apple Music ficaram de fora (protegidas)"))
        if (l.cloud > 0) parts.push(l.cloud + (l.cloud === 1 ? " está só no iCloud: baixe no app Música para aparecer" : " estão só no iCloud: baixe no app Música para aparecerem"))
        return parts.join(" · ")
    }
    Connections {
        target: library
        function onMusicAppChanged(json) { try { dlg.musicApp = JSON.parse(json) } catch (e) {} }
    }
    // Repeated songs (same artist, album and title): the app shows only the best copy.
    property var dupGroups: []
    property bool dupListOpen: false
    readonly property int dupHidden: { var n = 0; for (var i = 0; i < dupGroups.length; i++) n += dupGroups[i].copies.length - 1; return n }
    readonly property real dupBytes: { var b = 0; for (var i = 0; i < dupGroups.length; i++) for (var j = 1; j < dupGroups[i].copies.length; j++) b += dupGroups[i].copies[j].size; return b }
    readonly property bool dupPicked: { for (var i = 0; i < dupGroups.length; i++) if (dupGroups[i].picked) return true; return false }
    function refreshDupes() { try { dupGroups = JSON.parse(library.duplicatesJson()) } catch (e) { dupGroups = [] } }
    function sizeText(b) {
        return b >= 1073741824 ? (b / 1073741824).toFixed(1).replace(".", ",") + " GB" : Math.max(1, Math.round(b / 1048576)) + " MB"
    }
    Connections {
        target: library
        function onDuplicatesChanged() { if (dlg.visible) dlg.refreshDupes() }
        function onLibraryChanged() { if (dlg.visible) dlg.refreshDupes() }
    }
    // Copying the lyrics in the database to files beside the songs.
    property int lrcDone: 0
    property int lrcTotal: 0
    property bool lrcRunning: false
    property string lrcResult: ""
    function exportLyrics() { lrcRunning = true; lrcTotal = 0; lrcResult = ""; library.exportLyricsFiles() }
    Connections {
        target: library
        function onLyricsExportProgress(done, total) { dlg.lrcRunning = done < total; dlg.lrcDone = done; dlg.lrcTotal = total }
        function onLyricsExported(written, kept, failed, missing) {
            dlg.lrcRunning = false
            var parts = []
            parts.push(written === 0 ? "Nenhuma letra nova para copiar" : (written === 1 ? "1 letra copiada" : written + " letras copiadas") + " para as pastas")
            if (kept > 0) parts.push(kept + (kept === 1 ? " já estava lá" : " já estavam lá"))
            if (failed > 0) parts.push(failed + " em pastas sem permissão de escrita (ficam só no app)")
            if (missing > 0) parts.push(missing + (missing === 1 ? " música não encontrada agora (disco desconectado?)" : " músicas não encontradas agora (disco desconectado?)"))
            dlg.lrcResult = parts.join(", ")
        }
    }
    function open() { visible = true; card.forceActiveFocus() }
    function close() { visible = false }

    visible: false
    z: 60

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, Theme.dark ? 0.5 : 0.3)
        opacity: dlg.visible ? 1 : 0
        MouseArea { anchors.fill: parent; onClicked: dlg.close() }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(820, parent.width - 32)
        height: Math.min(640, parent.height - 32)
        radius: Theme.dialogRadius
        color: Theme.windowBg
        border.color: Theme.border; border.width: Theme.gnome ? 0 : 1
        clip: true
        focus: true
        Keys.onEscapePressed: dlg.close()
        MouseArea { anchors.fill: parent }   // swallow clicks

        // ---------- navigation ----------
        Rectangle {
            id: nav
            width: dlg.width < 640 ? 64 : 200
            anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
            color: Theme.sidebarBg
            radius: card.radius
            Rectangle { anchors { right: parent.right; top: parent.top; bottom: parent.bottom } width: card.radius; color: parent.color }
            Rectangle { visible: Theme.gnome; anchors { right: parent.right; top: parent.top; bottom: parent.bottom } width: 1; color: Theme.border; opacity: 0.6 }
            Text {
                id: navTitle
                visible: nav.width > 100
                x: Theme.material ? 20 : 16; y: 18
                text: "Preferências"
                color: Theme.fg
                font.family: Theme.displayFont; font.pointSize: Theme.headingSize; font.weight: Theme.headingWeight
            }
            Column {
                anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: 58; margins: 8 }
                spacing: 2
                Repeater {
                    model: [
                        { k: "look", i: "palette", t: "Aparência" },
                        { k: "play", i: "play", t: "Reprodução" },
                        { k: "lyrics", i: "lyrics", t: "Letras" },
                        { k: "library", i: "albums", t: "Biblioteca" },
                        { k: "advanced", i: "settings", t: "Avançado" }
                    ]
                    SidebarRow {
                        required property var modelData
                        width: parent.width
                        icon: modelData.i
                        text: nav.width > 100 ? modelData.t : ""
                        current: dlg.page === modelData.k
                        onClicked: { dlg.page = modelData.k; scroller.contentY = 0 }
                    }
                }
            }
        }

        // ---------- content ----------
        Item {
            anchors { left: nav.right; right: parent.right; top: parent.top; bottom: parent.bottom }
            Text {
                id: pageTitle
                x: 28; y: 18
                text: ({ look: "Aparência", play: "Reprodução", lyrics: "Letras", library: "Biblioteca", advanced: "Avançado" })[dlg.page]
                color: Theme.fg
                font.family: Theme.displayFont; font.pointSize: Theme.headingSize; font.weight: Theme.headingWeight
            }
            FlatButton {
                anchors { right: parent.right; top: parent.top; margins: 12 }
                icon: "close"; circular: true; size: 30
                onClicked: dlg.close()
            }
            Flickable {
                id: scroller
                anchors { left: parent.left; right: parent.right; top: parent.top; bottom: parent.bottom; topMargin: 56 }
                contentHeight: body.height + 32
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: OverlayScrollBar {}
                Column {
                    id: body
                    x: 24; width: scroller.width - 48
                    spacing: 22

                    // ======== Aparência ========
                    Group {
                        visible: dlg.page === "look"
                        title: "Tema"
                        description: "O visual inteiro muda: barra lateral, botões, controles e tipografia."
                        flat: true
                        Flow {
                            width: parent.width
                            spacing: 12
                            Repeater {
                                model: [
                                    { k: "gnome", t: "GNOME" },
                                    { k: "apple", t: "Apple" },
                                    { k: "material", t: "Android" },
                                    { k: "fluent", t: "Windows" }
                                ]
                                ThemeCard {
                                    required property var modelData
                                    look: modelData.k; label: modelData.t
                                    width: Math.max(120, Math.floor((body.width - 36) / 4))
                                    selected: dlg.get("theme") === modelData.k
                                    onClicked: dlg.set("theme", modelData.k)
                                }
                            }
                        }
                    }
                    Group {
                        visible: dlg.page === "look"
                        title: "Cores"
                        ChoiceRow {
                            title: "Estilo"
                            options: [{ v: "system", t: "Sistema" }, { v: "light", t: "Claro" }, { v: "dark", t: "Escuro" }]
                            value: dlg.get("scheme")
                            onPicked: (v) => dlg.set("scheme", v)
                        }
                        RowBase {
                            title: "Cor de destaque"
                            subtitle: dlg.get("accent") === "cover" ? "Muda com a capa da música tocando"
                                    : dlg.get("accent") === "system" ? "A mesma do sistema"
                                    : dlg.get("accent") === "theme" ? "A cor própria de cada tema" : "Cor escolhida"
                            tall: true
                            Column {
                                anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
                                spacing: 8
                                Segmented {
                                    anchors.right: parent.right
                                    options: [{ v: "theme", t: "Do tema" }, { v: "system", t: "Sistema" }, { v: "cover", t: "Capa" }]
                                    value: dlg.get("accent")
                                    onPicked: (v) => dlg.set("accent", v)
                                }
                                Row {
                                    anchors.right: parent.right
                                    spacing: 6
                                    Repeater {
                                        model: ["#3584e4", "#2190a4", "#3a944a", "#c88800", "#ed5b00", "#e62d42", "#d56199", "#9141ac", "#6f8396"]
                                        Rectangle {
                                            required property string modelData
                                            width: 22; height: 22; radius: 11
                                            color: modelData
                                            border.width: dlg.get("accent") === modelData ? 2 : 0
                                            border.color: Theme.fg
                                            Icon { anchors.centerIn: parent; visible: dlg.get("accent") === modelData; name: "check"; size: 12; color: "white" }
                                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: dlg.set("accent", parent.modelData) }
                                        }
                                    }
                                }
                            }
                        }
                        SwitchRow {
                            title: "Fundo do player com as cores da capa"
                            subtitle: "Desligado, o painel usa um fundo neutro escuro"
                            checked: dlg.get("panelcolors")
                            onToggled: dlg.set("panelcolors", !checked)
                        }
                    }
                    Group {
                        visible: dlg.page === "look"
                        title: "Layout"
                        ChoiceRow {
                            title: "Tamanho das capas"
                            options: [{ v: "small", t: "Pequeno" }, { v: "medium", t: "Médio" }, { v: "large", t: "Grande" }]
                            value: dlg.get("tilesize")
                            onPicked: (v) => dlg.set("tilesize", v)
                        }
                        SliderRow {
                            title: "Tamanho do texto"
                            from: 0.85; to: 1.3; step: 0.05
                            value: dlg.get("fontscale")
                            label: Math.round(value * 100) + "%"
                            onMoved: (v) => dlg.set("fontscale", v)
                        }
                        SwitchRow {
                            title: "Modo compacto"
                            subtitle: "Linhas mais baixas na barra lateral e nas listas"
                            checked: dlg.get("compact")
                            onToggled: dlg.set("compact", !checked)
                        }
                        SwitchRow {
                            title: "Reduzir animações"
                            subtitle: "Sem zoom da capa, deslizes e transições de página"
                            checked: dlg.get("reducemotion")
                            onToggled: dlg.set("reducemotion", !checked)
                        }
                    }

                    // ======== Reprodução ========
                    Group {
                        visible: dlg.page === "play"
                        title: "Volume"
                        SwitchRow {
                            title: "Normalizar volume (ReplayGain)"
                            subtitle: "Usa as tags de ganho para que as músicas toquem no mesmo volume"
                            checked: dlg.get("replaygain")
                            onToggled: dlg.set("replaygain", !checked)
                        }
                        ChoiceRow {
                            enabled: dlg.get("replaygain")
                            title: "Modo"
                            subtitle: "Álbum mantém as diferenças entre faixas de um mesmo disco"
                            options: [{ v: "track", t: "Faixa" }, { v: "album", t: "Álbum" }]
                            value: dlg.get("rgmode")
                            onPicked: (v) => dlg.set("rgmode", v)
                        }
                        SliderRow {
                            enabled: dlg.get("replaygain")
                            title: "Pré-amplificação"
                            subtitle: "Ajuste aplicado junto com o ReplayGain"
                            from: -12; to: 0; step: 0.5
                            value: dlg.get("preamp")
                            label: (value > 0 ? "+" : "") + value.toFixed(1).replace(".", ",") + " dB"
                            onMoved: (v) => dlg.set("preamp", v)
                        }
                        SwitchRow {
                            enabled: dlg.get("replaygain")
                            title: "Medir volume das músicas sem tags"
                            subtitle: "Calcula a loudness (EBU R128) de quem não tem ReplayGain, para as transições não darem saltos de volume"
                            checked: dlg.get("xfloud")
                            onToggled: dlg.set("xfloud", !checked)
                        }
                    }
                    Group {
                        visible: dlg.page === "play"
                        title: "Transição entre músicas"
                        description: "Como uma música passa para a próxima. Métodos inspirados no MPD (MixRamp), Mixxx (Auto DJ), Strawberry e Audacious."
                        Repeater {
                            model: [
                                { v: "off", t: "Corte seco", s: "Uma música termina e a outra começa, como num CD" },
                                { v: "gapless", t: "Sem intervalo (gapless)", s: "A próxima já fica carregada e entra no instante em que a atual acaba" },
                                { v: "crossfade", t: "Crossfade", s: "A música atual vai sumindo enquanto a próxima vai crescendo" },
                                { v: "smart", t: "Mixagem inteligente", s: "Analisa o áudio e sobrepõe só as partes calmas: o fim que já está sumindo e a entrada da próxima" }
                            ]
                            RadioRow {
                                required property var modelData
                                title: modelData.t; subtitle: modelData.s
                                checked: dlg.get("xfmode") === modelData.v
                                onPicked: dlg.set("xfmode", modelData.v)
                            }
                        }
                    }
                    Group {
                        visible: dlg.page === "play" && (dlg.get("xfmode") === "crossfade" || dlg.get("xfmode") === "smart")
                        title: "Crossfade"
                        CurvePreview {
                            curve: dlg.get("xfcurve")
                            seconds: dlg.get("xfdur")
                        }
                        SliderRow {
                            title: dlg.get("xfmode") === "smart" ? "Duração máxima" : "Duração"
                            subtitle: dlg.get("xfmode") === "smart" ? "A mixagem inteligente escolhe o tempo de cada transição até este limite (×1,5)" : "Quanto tempo as duas músicas tocam juntas"
                            from: 1; to: 12; step: 0.5
                            value: dlg.get("xfdur")
                            label: value.toFixed(value % 1 ? 1 : 0).replace(".", ",") + " s"
                            onMoved: (v) => dlg.set("xfdur", v)
                        }
                        ChoiceRow {
                            title: "Curva"
                            subtitle: ({ equal: "Potência constante: o volume não afunda no meio", linear: "Volume muda em linha reta (afunda um pouco no meio)",
                                         scurve: "Começa e termina devagar, troca rápido no meio", exp: "Troca rápida no meio, como um corte de DJ, sem buraco no volume" })[dlg.get("xfcurve")] || ""
                            options: [{ v: "equal", t: "Suave" }, { v: "linear", t: "Linear" }, { v: "scurve", t: "Curva S" }, { v: "exp", t: "DJ" }]
                            value: dlg.get("xfcurve")
                            onPicked: (v) => dlg.set("xfcurve", v)
                        }
                        SwitchRow {
                            title: "Crossfade ao trocar de música manualmente"
                            subtitle: "Ao pular ou escolher outra música, uma transição curta (até 2 s) em vez de um corte"
                            checked: dlg.get("xfmanual")
                            onToggled: dlg.set("xfmanual", !checked)
                        }
                        SwitchRow {
                            visible: dlg.get("xfmode") === "smart"
                            title: "Alinhar na batida (experimental)"
                            subtitle: "Quando as duas músicas têm andamento parecido, a transição começa numa batida e a próxima entra na primeira batida dela"
                            checked: dlg.get("xfbeat")
                            onToggled: dlg.set("xfbeat", !checked)
                        }
                    }
                    Group {
                        visible: dlg.page === "play"
                        title: "Ajustes das transições"
                        SwitchRow {
                            enabled: dlg.get("xfmode") !== "off"
                            title: "Pular silêncio no começo e no fim"
                            subtitle: "Ignora os segundos mudos das faixas, para a próxima entrar no tempo certo"
                            checked: dlg.get("xftrim")
                            onToggled: dlg.set("xftrim", !checked)
                        }
                        SwitchRow {
                            enabled: dlg.get("xfmode") === "crossfade" || dlg.get("xfmode") === "smart"
                            title: "Álbuns sem crossfade"
                            subtitle: "Faixas seguidas do mesmo álbum tocam sem intervalo, sem cortar discos ao vivo e álbuns contínuos"
                            checked: dlg.get("xfalbum")
                            onToggled: dlg.set("xfalbum", !checked)
                        }
                        SwitchRow {
                            title: "Fade ao pausar e retomar"
                            subtitle: "Abaixa o som por um instante em vez de cortar de uma vez"
                            checked: dlg.get("xfpause")
                            onToggled: dlg.set("xfpause", !checked)
                        }
                        SliderRow {
                            enabled: dlg.get("xfmode") === "gapless" || (dlg.get("xfmode") === "smart" && dlg.get("xfbeat")) || dlg.get("xfalbum")
                            title: "Atraso para começar a próxima"
                            subtitle: "O tempo que o sistema leva para soltar o som de uma música que começou. Se as batidas ficarem desencontradas ou sobrar um silêncio sem intervalo, ajuste aqui"
                            from: 0; to: 300; step: 10
                            value: dlg.get("xflatency")
                            label: Math.round(value) + " ms"
                            onMoved: (v) => dlg.set("xflatency", v)
                        }
                    }
                    Group {
                        visible: dlg.page === "play"
                        title: "Fila"
                        SwitchRow {
                            title: "Reprodução automática"
                            subtitle: "Quando a fila acabar, continua com músicas parecidas"
                            checked: dlg.get("autoplay")
                            onToggled: dlg.set("autoplay", !checked)
                        }
                        SwitchRow {
                            title: "Retomar de onde parou"
                            subtitle: "Ao abrir o app, volta a fila e a posição da última música"
                            checked: dlg.get("restore")
                            onToggled: dlg.set("restore", !checked)
                        }
                        ChoiceRow {
                            title: "Tempo à direita da barra"
                            options: [{ v: "remaining", t: "Restante" }, { v: "total", t: "Duração" }]
                            value: dlg.get("remaining") ? "remaining" : "total"
                            onPicked: (v) => dlg.set("remaining", v === "remaining")
                        }
                    }

                    // ======== Letras ========
                    Group {
                        visible: dlg.page === "lyrics"
                        title: "Busca"
                        SwitchRow {
                            title: "Baixar letras automaticamente"
                            subtitle: "Procura no LRCLIB as letras que não estão ao lado dos arquivos"
                            checked: dlg.get("autolyrics")
                            onToggled: dlg.set("autolyrics", !checked)
                        }
                    }
                    Group {
                        visible: dlg.page === "lyrics"
                        title: "Significado das letras"
                        description: "Explicações do Genius na tela da letra: o que a música conta e o que cada trecho quer dizer. Muitas explicações estão em inglês."
                        SwitchRow {
                            title: "Mostrar o significado"
                            subtitle: "Botão Significado na tela da letra e um balão ao lado das linhas explicadas"
                            checked: dlg.get("genius")
                            onToggled: dlg.set("genius", !checked)
                        }
                        FieldRow {
                            enabled: dlg.get("genius")
                            title: "Chave do Genius"
                            subtitle: dlg.get("geniustoken") ? "Conectado. As explicações abertas ficam guardadas no computador" : "Grátis: crie um app em genius.com/api-clients e copie o “Client Access Token”"
                            text: dlg.get("geniustoken")
                            secret: true
                            placeholder: "Cole a chave aqui"
                            onCommitted: (t) => dlg.set("geniustoken", t)
                        }
                        ButtonRow {
                            enabled: dlg.get("genius")
                            title: "Como conseguir a chave"
                            subtitle: "Entre com sua conta do Genius, clique em “New API Client”, preencha nome e site (pode ser github.com), salve e toque em “Generate Access Token”"
                            button: "Abrir o Genius"
                            onClicked: Qt.openUrlExternally("https://genius.com/api-clients")
                        }
                    }
                    Group {
                        visible: dlg.page === "lyrics"
                        title: "Arquivos de letra"
                        SwitchRow {
                            title: "Salvar letras ao lado das músicas"
                            subtitle: "Cada letra baixada vira um arquivo .lrc (ou .txt, se não for sincronizada) na pasta da música, com o mesmo nome. Assim ela não se perde e qualquer player encontra. Arquivos que já existem nunca são trocados"
                            checked: dlg.get("lrcbeside")
                            onToggled: { var on = !checked; dlg.set("lrcbeside", on); if (on) dlg.exportLyrics() }
                        }
                        ButtonRow {
                            visible: dlg.get("lrcbeside")
                            title: "Letras guardadas no app"
                            subtitle: dlg.lrcRunning
                                ? (dlg.lrcTotal > 0 ? "Copiando… " + dlg.lrcDone + " de " + dlg.lrcTotal : "Copiando…")
                                : dlg.lrcResult || "Copia para as pastas as letras que foram baixadas ou escritas antes e ainda estão só dentro do app"
                            button: "Copiar agora"
                            onClicked: dlg.exportLyrics()
                        }
                    }
                    Group {
                        visible: dlg.page === "lyrics"
                        title: "Exibição"
                        SwitchRow {
                            title: "Letra no painel do player"
                            subtitle: "Mostra a letra embaixo dos controles; clique para ampliar"
                            checked: dlg.get("lyricspanel")
                            onToggled: dlg.set("lyricspanel", !checked)
                        }
                        SwitchRow {
                            title: "Separar duetos"
                            subtitle: "Segunda voz do lado direito, como no Apple Music"
                            checked: dlg.get("duets")
                            onToggled: dlg.set("duets", !checked)
                        }
                        ChoiceRow {
                            title: "Tamanho da letra"
                            options: [{ v: 0.85, t: "Pequeno" }, { v: 1, t: "Médio" }, { v: 1.2, t: "Grande" }]
                            value: dlg.get("lyricsscale")
                            onPicked: (v) => dlg.set("lyricsscale", v)
                        }
                        SliderRow {
                            title: "Ajuste de sincronia"
                            subtitle: "Adianta ou atrasa todas as letras sincronizadas"
                            from: -2000; to: 2000; step: 100
                            value: dlg.get("lyricsoffset")
                            label: (value > 0 ? "+" : "") + (value / 1000).toFixed(1).replace(".", ",") + " s"
                            onMoved: (v) => dlg.set("lyricsoffset", v)
                        }
                    }
                    Group {
                        visible: dlg.page === "lyrics"
                        title: "Conteúdo explícito"
                        SwitchRow {
                            title: "Mostrar o selo E"
                            subtitle: "Ao lado do nome das músicas marcadas como explícitas no arquivo ou no servidor"
                            checked: dlg.get("explicit")
                            onToggled: dlg.set("explicit", !checked)
                        }
                        SwitchRow {
                            title: "Detectar pela letra"
                            subtitle: "Marca também as músicas cuja letra tem palavrões, quando o arquivo não diz nada"
                            enabled: dlg.get("explicit")
                            opacity: enabled ? 1 : 0.5
                            checked: dlg.get("explicitlyrics")
                            onToggled: dlg.set("explicitlyrics", !checked)
                        }
                    }

                    // ======== Biblioteca ========
                    // iPhone/iPad: the Music app library (songs synced by iTunes or Finder).
                    Group {
                        visible: dlg.page === "library" && dlg.musicApp.access !== "unsupported"
                        title: "App Música do iPhone"
                        description: "As músicas que você passa pelo iTunes (Windows) ou pelo Finder (Mac) ficam no app Música. O Arara toca essas músicas direto de lá, sem copiar nada. As do Apple Music são protegidas pela Apple e só tocam no app Música."
                        SwitchRow {
                            title: "Mostrar as músicas do app Música"
                            subtitle: dlg.musicAppSummary()
                            checked: dlg.get("musiclib")
                            onToggled: {
                                var on = !checked
                                dlg.set("musiclib", on)
                                if (on) library.syncMusicApp(true)
                                else library.forgetMusicApp()
                            }
                        }
                        ButtonRow {
                            visible: dlg.get("musiclib") && dlg.musicApp.access === "ok"
                            enabled: !dlg.musicApp.busy
                            title: "Ler de novo"
                            subtitle: "O Arara já lê sozinho quando você sincroniza, mas dá para forçar aqui"
                            button: dlg.musicApp.busy ? "Lendo…" : "Ler agora"
                            onClicked: library.syncMusicApp(true)
                        }
                        ButtonRow {
                            visible: dlg.get("musiclib") && (dlg.musicApp.access === "denied" || dlg.musicApp.access === "restricted")
                            title: "Sem permissão"
                            subtitle: dlg.musicApp.access === "restricted"
                                ? "O Tempo de Uso do iPhone não deixa outros apps lerem a biblioteca"
                                : "Libere em Ajustes › Arara Music › Mídia e Apple Music"
                            button: "Abrir Ajustes"
                            onClicked: Qt.openUrlExternally("app-settings:")
                        }
                    }
                    Group {
                        visible: dlg.page === "library"
                        title: "Informações"
                        SwitchRow {
                            title: "Buscar informações online"
                            subtitle: "Créditos, biografia e foto dos artistas e dados dos álbuns no MusicBrainz e na Wikipédia. Só o nome da música, do álbum ou do artista é enviado"
                            checked: dlg.get("onlineinfo")
                            onToggled: dlg.set("onlineinfo", !checked)
                        }
                        SwitchRow {
                            title: "Buscar de toda a biblioteca"
                            subtitle: dlg.get("onlineinfo")
                                ? (library.infoProgress ? library.infoProgress + ". " : "") + "Procura em segundo plano todos os artistas e álbuns, uma consulta por segundo, para as páginas abrirem já carregadas. Continua de onde parou ao reabrir o app"
                                : "Ligue “Buscar informações online” para usar"
                            enabled: dlg.get("onlineinfo")
                            opacity: enabled ? 1 : 0.5
                            checked: dlg.get("infoprefetch")
                            onToggled: dlg.set("infoprefetch", !checked)
                        }
                        SwitchRow {
                            title: "Salvar junto com as músicas"
                            subtitle: "Guarda as informações num arquivo oculto na pasta de cada álbum e artista (.arara-album.json, .arara-artist.json e a foto), assim elas continuam lá mesmo se o app for reinstalado. Em discos somente leitura, ficam só no app"
                            enabled: dlg.get("onlineinfo")
                            opacity: enabled ? 1 : 0.5
                            checked: dlg.get("infofiles")
                            onToggled: dlg.set("infofiles", !checked)
                        }
                    }
                    Group {
                        visible: dlg.page === "library"
                        title: "Capas animadas"
                        SwitchRow {
                            title: "Baixar capas animadas"
                            subtitle: dlg.get("onlineinfo")
                                ? "Quando o álbum tem uma capa animada no Apple Music, ela toca sem som na página do álbum e no painel. Cada uma é baixada uma vez (cerca de 2 MB) e fica guardada. Usa o serviço não oficial artwork.m8tec.top, que recebe só o nome do álbum e do artista"
                                : "Ligue “Buscar informações online” para usar"
                            enabled: dlg.get("onlineinfo")
                            opacity: enabled ? 1 : 0.5
                            checked: dlg.get("motioncovers")
                            onToggled: { dlg.set("motioncovers", !checked); dlg.refreshMotion() }
                        }
                        ButtonRow {
                            visible: dlg.get("motioncovers") && dlg.get("onlineinfo")
                            title: "Todos os álbuns"
                            subtitle: dlg.motionTotal > 0
                                ? "Procurando… " + dlg.motionDone + " de " + dlg.motionTotal + " álbuns, " + dlg.motionFound + " com capa animada"
                                : dlg.motionResult || "Sem isso, a capa animada é procurada quando você abre o álbum ou toca uma música dele"
                            button: "Baixar agora"
                            onClicked: { dlg.motionBulk = true; dlg.motionResult = "Todos os álbuns já foram procurados"; library.downloadAllMotionCovers() }
                        }
                        ButtonRow {
                            visible: dlg.motionFiles > 0
                            title: dlg.motionAlbums.length > 0 && dlg.motionListOpen
                                ? (dlg.motionAlbums.length === 1 ? "1 álbum com capa animada" : dlg.motionAlbums.length + " álbuns com capa animada")
                                : "Álbuns com capa animada"
                            subtitle: dlg.motionListOpen ? "Clique num álbum para abrir e ver a capa animando" : "Veja quais álbuns ganharam capa animada"
                            button: dlg.motionListOpen ? "Esconder" : "Ver álbuns"
                            onClicked: { dlg.motionListOpen = !dlg.motionListOpen; if (dlg.motionListOpen) dlg.refreshMotionAlbums() }
                        }
                        Repeater {
                            model: dlg.motionListOpen ? dlg.motionAlbums : []
                            delegate: MotionAlbumRow {
                                required property var modelData
                                album: modelData
                                onClicked: dlg.openAlbum(modelData.id)
                            }
                        }
                        ButtonRow {
                            visible: dlg.motionFiles > 0
                            title: "Capas animadas guardadas"
                            subtitle: dlg.motionFiles + (dlg.motionFiles === 1 ? " capa, " : " capas, ") + (dlg.motionBytes / 1048576).toFixed(1).replace(".", ",") + " MB no disco"
                            button: "Apagar"
                            destructive: true
                            onClicked: { library.clearMotionCovers(); dlg.motionResult = ""; dlg.motionAlbums = []; dlg.motionListOpen = false; dlg.refreshMotion(); Prefs.motionCleared() }
                        }
                    }
                    Group {
                        visible: dlg.page === "library"
                        title: "Arquivos"
                        ButtonRow {
                            title: "Pastas de música"
                            subtitle: "Escolha quais pastas fazem parte da biblioteca"
                            button: "Gerenciar…"
                            onClicked: { dlg.close(); dlg.chooseFolders() }
                        }
                        ButtonRow {
                            title: "Reindexar"
                            subtitle: "Lê de novo as tags e capas de todas as pastas"
                            button: "Reindexar agora"
                            onClicked: dlg.rescan()
                        }
                        ButtonRow {
                            title: "Capas dos álbuns"
                            subtitle: "Escolhe de novo a capa de cada álbum pela imagem que a maioria das faixas e a pasta do álbum usam. As capas que você escolheu à mão não mudam"
                            button: "Refazer capas"
                            onClicked: dlg.rebuildCovers()
                        }
                    }
                    Group {
                        visible: dlg.page === "library"
                        title: "Músicas repetidas"
                        description: "Quando a mesma música aparece mais de uma vez (mesmo artista, álbum e título, com duração parecida), o app mostra só a cópia de melhor qualidade: sem perdas antes de comprimida, depois mais bits, taxa de amostragem e kbps. Nenhum arquivo é apagado."
                        SwitchRow {
                            title: "Mostrar só a melhor cópia"
                            subtitle: dlg.get("hidedupes") ? "As outras cópias ficam escondidas da biblioteca, da busca e das playlists" : "Desligado, todas as cópias aparecem"
                            checked: dlg.get("hidedupes")
                            onToggled: dlg.set("hidedupes", !checked)
                        }
                        ButtonRow {
                            title: dlg.dupGroups.length === 0 ? "Nenhuma música repetida"
                                 : dlg.dupGroups.length === 1 ? "1 música com mais de uma cópia" : dlg.dupGroups.length + " músicas com mais de uma cópia"
                            subtitle: dlg.dupGroups.length === 0 ? "Sua biblioteca não tem cópias da mesma música"
                                : (dlg.dupHidden === 1 ? "1 cópia" : dlg.dupHidden + " cópias") + (dlg.get("hidedupes") ? " escondida" + (dlg.dupHidden === 1 ? "" : "s") : " a mais")
                                  + ", ocupando " + dlg.sizeText(dlg.dupBytes) + " no disco"
                            button: dlg.dupListOpen ? "Esconder" : "Ver lista"
                            enabled: dlg.dupGroups.length > 0
                            onClicked: dlg.dupListOpen = !dlg.dupListOpen
                        }
                        Repeater {
                            model: dlg.dupListOpen ? dlg.dupGroups : []
                            delegate: DupRow {
                                required property var modelData
                                group: modelData
                                onOpenAlbum: (id) => dlg.openAlbum(id)
                                onKeep: (id) => library.keepCopy(id)
                            }
                        }
                        ButtonRow {
                            visible: dlg.dupPicked
                            title: "Cópias escolhidas por você"
                            subtitle: "Voltar a mostrar sempre a cópia de melhor qualidade"
                            button: "Restaurar"
                            onClicked: library.forgetKeptCopies()
                        }
                    }
                    Group {
                        visible: dlg.page === "library"
                        title: "Barra lateral"
                        description: "Esconda o que você não usa. As seções podem ser recolhidas clicando no título."
                        Repeater {
                            model: [
                                { k: "genre", t: "Gêneros" }, { k: "year", t: "Anos" }, { k: "composer", t: "Compositores" },
                                { k: "folder", t: "Pastas" }, { k: "added", t: "Adicionadas recentemente" }, { k: "recent", t: "Tocadas recentemente" },
                                { k: "mostplayed", t: "Mais tocadas" }, { k: "recap", t: "Retrospectiva" }, { k: "servers", t: "Servidores" }
                            ]
                            SwitchRow {
                                required property var modelData
                                title: modelData.t
                                checked: (dlg.get("hidden") || []).indexOf(modelData.k) < 0
                                onToggled: {
                                    var h = (dlg.get("hidden") || []).slice()
                                    var i = h.indexOf(modelData.k)
                                    if (i >= 0) h.splice(i, 1); else h.push(modelData.k)
                                    dlg.set("hidden", h)
                                }
                            }
                        }
                    }
                    Group {
                        visible: dlg.page === "library"
                        title: "Retrospectiva"
                        description: "O tempo que você passa ouvindo cada música, artista e álbum. Fica só neste computador."
                        SwitchRow {
                            title: "Registrar o que eu ouço"
                            subtitle: "Pausas e partes puladas não contam"
                            checked: dlg.get("listening")
                            onToggled: dlg.set("listening", !checked)
                        }
                        ButtonRow {
                            title: "Apagar histórico de escuta"
                            subtitle: "Zera todas as retrospectivas. Não dá para desfazer."
                            button: "Apagar…"
                            destructive: true
                            onClicked: dlg.clearHistory()
                        }
                    }
                    // ======== Avançado ========
                    Group {
                        visible: dlg.page === "advanced"
                        title: "Janela"
                        ChoiceRow {
                            title: "Botões da janela"
                            subtitle: Theme.apple ? "O tema Apple sempre mostra os três" : "O GNOME mostra só o fechar por padrão"
                            enabled: !Theme.apple
                            options: [{ v: "close", t: "Só fechar" }, { v: "all", t: "Minimizar, maximizar e fechar" }]
                            value: dlg.get("winbuttons")
                            onPicked: (v) => dlg.set("winbuttons", v)
                        }
                    }
                    Group {
                        visible: dlg.page === "advanced"
                        title: "Restaurar"
                        ButtonRow {
                            title: "Voltar às configurações padrão"
                            subtitle: "Tema, cores, reprodução e letras. Biblioteca e playlists não mudam."
                            button: "Restaurar"
                            destructive: true
                            onClicked: dlg.resetAll()
                        }
                    }
                }
            }
        }
    }

    // ---------- building blocks ----------
    // A titled group of rows. GNOME/macOS: one boxed card. Material: tonal card.
    // Fluent: each row is its own card (Windows Settings).
    component Group: Column {
        id: g
        property string title: ""
        property string description: ""
        property bool flat: false
        default property alias rows: inner.data
        width: body.width
        spacing: 8
        Text {
            visible: g.title !== ""
            text: g.title
            color: Theme.fg
            font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.Bold
        }
        Text {
            visible: g.description !== ""
            width: parent.width; wrapMode: Text.Wrap
            text: g.description
            color: Theme.dimFg
            font.family: Theme.font; font.pointSize: Theme.fontSize - 1
        }
        Rectangle {
            width: parent.width
            height: inner.height
            radius: Theme.cardRadius
            color: g.flat || Theme.fluent ? "transparent" : Theme.cardBg
            border.width: g.flat || Theme.fluent || Theme.material ? 0 : 1
            border.color: Theme.border
            clip: !g.flat
            Column {
                id: inner
                width: parent.width
                spacing: Theme.fluent && !g.flat ? 3 : 0
            }
        }
    }

    component RowBase: Rectangle {
        id: rb
        property string title: ""
        property string subtitle: ""
        property bool tall: false
        width: body.width
        height: Math.max(tall ? 84 : (subtitle ? 64 : 52), texts.implicitHeight + 20)
        radius: Theme.fluent ? 4 : 0
        color: Theme.fluent ? Theme.cardBg : "transparent"
        border.width: Theme.fluent ? 1 : 0
        border.color: Theme.border
        opacity: enabled ? 1 : 0.5
        // separator between rows of a boxed list
        Rectangle {
            visible: !Theme.fluent && rb.y > 0
            anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: Theme.apple ? 14 : 0 }
            height: 1; color: Theme.border; opacity: Theme.material ? 0 : 0.7
        }
        Column {
            id: texts
            anchors { left: parent.left; leftMargin: 14; verticalCenter: parent.verticalCenter; right: parent.right; rightMargin: 14 + rb.trailingWidth }
            spacing: 2
            Text { width: parent.width; text: rb.title; color: Theme.fg; elide: Text.ElideRight; font.family: Theme.font; font.pointSize: Theme.fontSize }
            Text { visible: rb.subtitle !== ""; width: parent.width; text: rb.subtitle; color: Theme.dimFg; wrapMode: Text.Wrap; font.family: Theme.font; font.pointSize: Theme.fontSize - 1.5 }
        }
        property real trailingWidth: 200
    }

    component SwitchRow: RowBase {
        id: sr
        property bool checked: false
        signal toggled()
        trailingWidth: tg.width + 12
        Toggle { id: tg; anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter } checked: sr.checked; onToggled: sr.toggled() }
        MouseArea { anchors { fill: parent; rightMargin: tg.width + 20 } cursorShape: Qt.PointingHandCursor; onClicked: sr.toggled() }
    }

    // AdwActionRow with a radio check (one choice out of a list).
    component RadioRow: RowBase {
        id: rr
        property bool checked: false
        signal picked()
        trailingWidth: 34
        Rectangle {
            anchors { right: parent.right; rightMargin: 16; verticalCenter: parent.verticalCenter }
            width: 20; height: 20; radius: 10
            color: rr.checked ? Theme.accent : "transparent"
            border.width: rr.checked ? 0 : 2
            border.color: Theme.dark ? Qt.rgba(1, 1, 1, 0.3) : Qt.rgba(0, 0, 0, 0.25)
            Rectangle { visible: rr.checked; anchors.centerIn: parent; width: 8; height: 8; radius: 4; color: Theme.accentInk }
        }
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: rr.picked() }
    }

    // Drawing of the fade: the current song (grey) going out, the next (accent) coming in.
    component CurvePreview: RowBase {
        id: cp
        property string curve: "equal"
        property real seconds: 6
        height: 112
        trailingWidth: 0
        Canvas {
            id: cv
            anchors { fill: parent; margins: 14; leftMargin: 18; rightMargin: 18 }
            property string curve: cp.curve
            property color inColor: Theme.accent
            property color outColor: Theme.dimFg
            property color gridColor: Theme.border
            onCurveChanged: requestPaint()
            onInColorChanged: requestPaint()
            onWidthChanged: requestPaint()
            function g(p) {
                switch (curve) {
                case "linear": return [1 - p, p]
                case "scurve": { var s = p * p * (3 - 2 * p); return [1 - s, s] }
                case "exp": { var q = Math.max(0, Math.min(1, (p - 0.3) / 0.4)); q = q * q * (3 - 2 * q); return [Math.cos(q * Math.PI / 2), Math.sin(q * Math.PI / 2)] }
                default: return [Math.cos(p * Math.PI / 2), Math.sin(p * Math.PI / 2)]
                }
            }
            onPaint: {
                var c = getContext("2d"); c.reset()
                var w = width, h = height - 18
                c.strokeStyle = gridColor; c.lineWidth = 1
                c.beginPath(); c.moveTo(0, h + 0.5); c.lineTo(w, h + 0.5); c.stroke()
                for (var k = 0; k < 2; k++) {
                    c.beginPath()
                    c.strokeStyle = k ? inColor : outColor
                    c.lineWidth = 3; c.lineCap = "round"
                    for (var i = 0; i <= 80; i++) {
                        var p = i / 80, y = h - g(p)[k] * (h - 4)
                        if (i === 0) c.moveTo(p * w, y); else c.lineTo(p * w, y)
                    }
                    c.stroke()
                }
            }
        }
        Text {
            anchors { left: parent.left; bottom: parent.bottom; leftMargin: 18; bottomMargin: 8 }
            text: "música atual"; color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 2
        }
        Text {
            anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 8 }
            text: cp.seconds.toFixed(cp.seconds % 1 ? 1 : 0).replace(".", ",") + " s"; color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 2
        }
        Text {
            anchors { right: parent.right; bottom: parent.bottom; rightMargin: 18; bottomMargin: 8 }
            text: "próxima"; color: Theme.accent; font.family: Theme.font; font.pointSize: Theme.fontSize - 2; font.weight: Font.DemiBold
        }
    }

    component ChoiceRow: RowBase {
        id: cr
        property var options: []
        property var value
        signal picked(var v)
        trailingWidth: seg.width + 12
        Segmented { id: seg; anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter } options: cr.options; value: cr.value; onPicked: (v) => cr.picked(v) }
    }

    component SliderRow: RowBase {
        id: slr
        property real from: 0
        property real to: 1
        property real step: 0.1
        property real value: 0
        property string label: ""
        signal moved(real v)
        trailingWidth: 250
        Row {
            anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
            spacing: 10
            ThemedSlider {
                anchors.verticalCenter: parent.verticalCenter
                width: 170
                from: slr.from; to: slr.to; stepSize: slr.step; snapMode: Slider.SnapAlways
                value: slr.value
                onMoved: slr.moved(value)
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: 64; horizontalAlignment: Text.AlignRight
                text: slr.label; color: Theme.dimFg
                font.family: Theme.font; font.pointSize: Theme.fontSize - 1
            }
        }
    }

    // One album of the "with animated cover" list: cover, title, artist; opens the album.
    component MotionAlbumRow: RowBase {
        id: mr
        property var album: ({})
        signal clicked()
        title: ""
        trailingWidth: 30
        height: 56
        color: ma.containsMouse ? Theme.hover : (Theme.fluent ? Theme.cardBg : "transparent")
        CoverArt {
            id: mrArt
            anchors { left: parent.left; leftMargin: 14; verticalCenter: parent.verticalCenter }
            width: 40; height: 40
            source: mr.album.cover || ""
        }
        Column {
            anchors { left: mrArt.right; leftMargin: 12; right: parent.right; rightMargin: 40; verticalCenter: parent.verticalCenter }
            spacing: 2
            Text { width: parent.width; text: mr.album.title || ""; color: Theme.fg; elide: Text.ElideRight; font.family: Theme.font; font.pointSize: Theme.fontSize }
            Text { width: parent.width; text: (mr.album.artist || "") + (mr.album.year ? " · " + mr.album.year : ""); color: Theme.dimFg; elide: Text.ElideRight; font.family: Theme.font; font.pointSize: Theme.fontSize - 1.5 }
        }
        Icon { anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter } name: "go-next"; size: 16; color: Theme.dimFg }
        MouseArea { id: ma; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: mr.clicked() }
    }

    // One repeated song: title, artist · album, then each copy (kept one first)
    // with its quality and where it is; the others can be shown instead.
    component DupRow: Rectangle {
        id: dr
        property var group: ({ copies: [] })
        signal openAlbum(int id)
        signal keep(int id)
        width: body.width
        height: dcol.height + 20
        radius: Theme.fluent ? 4 : 0
        color: Theme.fluent ? Theme.cardBg : "transparent"
        border.width: Theme.fluent ? 1 : 0
        border.color: Theme.border
        Rectangle {
            visible: !Theme.fluent
            anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: Theme.apple ? 14 : 0 }
            height: 1; color: Theme.border; opacity: Theme.material ? 0 : 0.7
        }
        Column {
            id: dcol
            x: 14; y: 10; width: parent.width - 28
            spacing: 6
            Column {
                width: parent.width
                spacing: 1
                Text { width: parent.width; text: dr.group.title || ""; color: Theme.fg; elide: Text.ElideRight; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold }
                Text {
                    width: parent.width; elide: Text.ElideRight
                    text: (dr.group.artist || "") + (dr.group.album ? " · " + dr.group.album : "")
                    color: albArea.containsMouse ? Theme.accentFg : Theme.dimFg
                    font.family: Theme.font; font.pointSize: Theme.fontSize - 1.5; font.underline: albArea.containsMouse
                    MouseArea { id: albArea; anchors.fill: parent; enabled: !!dr.group.albumId; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: dr.openAlbum(dr.group.albumId) }
                }
            }
            Repeater {
                model: dr.group.copies
                Item {
                    id: cp
                    required property var modelData
                    required property int index
                    readonly property bool kept: index === 0
                    width: dcol.width
                    height: Math.max(cpText.height, keepBt.visible ? keepBt.height : 0)
                    Rectangle {
                        id: mark
                        anchors { left: parent.left; top: parent.top; topMargin: 2 }
                        width: 18; height: 18; radius: 9
                        color: cp.kept ? Theme.accent : "transparent"
                        border.width: cp.kept ? 0 : 1.5
                        border.color: Theme.border
                        Icon { anchors.centerIn: parent; visible: cp.kept; name: "check"; size: 11; color: Theme.accentInk }
                    }
                    Column {
                        id: cpText
                        anchors { left: mark.right; leftMargin: 10; right: keepBt.visible ? keepBt.left : parent.right; rightMargin: 10 }
                        spacing: 1
                        Row {
                            spacing: 8
                            Text {
                                text: cp.modelData.quality || "Formato desconhecido"
                                color: cp.kept ? Theme.fg : Theme.dimFg
                                font.family: Theme.font; font.pointSize: Theme.fontSize - 1; font.weight: cp.kept ? Font.DemiBold : Font.Normal
                            }
                            Rectangle {
                                visible: cp.modelData.lossless
                                anchors.verticalCenter: parent.verticalCenter
                                width: llText.implicitWidth + 10; height: llText.implicitHeight + 2; radius: height / 2
                                color: "transparent"; border.width: 1; border.color: Theme.dimFg
                                Text { id: llText; anchors.centerIn: parent; text: "Sem perdas"; color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 3; font.weight: Font.DemiBold }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: cp.kept ? (dr.group.picked ? "escolhida por você" : "mostrada no app") : dlg.sizeText(cp.modelData.size)
                                color: cp.kept ? Theme.accentFg : Theme.dimFg
                                font.family: Theme.font; font.pointSize: Theme.fontSize - 2
                            }
                        }
                        Text {
                            width: parent.width
                            text: cp.modelData.path
                            elide: Text.ElideMiddle
                            color: Theme.dimFg
                            font.family: Theme.font; font.pointSize: Theme.fontSize - 2
                        }
                    }
                    FlatButton {
                        id: keepBt
                        visible: !cp.kept
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        text: "Mostrar esta"
                        onClicked: dr.keep(cp.modelData.id)
                    }
                }
            }
        }
    }

    component ButtonRow: RowBase {
        id: br
        property string button: ""
        property bool destructive: false
        signal clicked()
        trailingWidth: bt.width + 12
        FlatButton {
            id: bt
            anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
            text: br.button
            color: br.destructive ? (hovered ? Qt.rgba(1, 0, 0, 0.12) : Theme.hover) : (hovered ? Theme.pressed : Theme.hover)
            onClicked: br.clicked()
        }
    }

    component FieldRow: RowBase {
        id: fr
        property string text: ""
        property bool secret: false
        property string placeholder: ""
        signal committed(string t)
        trailingWidth: 232
        Rectangle {
            anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
            width: 220; height: 34; radius: Math.min(Theme.radius, 8)
            color: Theme.fieldBg
            border.color: fi.activeFocus ? Theme.accent : Theme.fluent ? Theme.border : "transparent"; border.width: fi.activeFocus ? 2 : 1
            TextInput {
                id: fi
                anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                verticalAlignment: TextInput.AlignVCenter
                text: fr.text; clip: true
                echoMode: fr.secret && !activeFocus ? TextInput.Password : TextInput.Normal
                autoScroll: activeFocus
                Text {
                    anchors.fill: parent; verticalAlignment: Text.AlignVCenter
                    visible: fi.text === "" && !fi.activeFocus
                    text: fr.placeholder; color: Theme.dimFg; elide: Text.ElideRight
                    font.family: Theme.font; font.pointSize: Theme.fontSize
                }
                color: Theme.fg; selectionColor: Theme.accent; selectedTextColor: Theme.accentInk
                font.family: Theme.font; font.pointSize: Theme.fontSize
                onEditingFinished: if (text !== fr.text) fr.committed(text.trim())
            }
        }
    }

    // Segmented buttons in the current look (GNOME linked buttons, macOS
    // segmented control, Material segmented button, Fluent selector bar).
    component Segmented: Rectangle {
        id: sg
        property var options: []
        property var value
        signal picked(var v)
        width: segRow.width + (Theme.material ? 0 : 4); height: Theme.material ? 36 : 30
        radius: Theme.material ? height / 2 : Math.min(Theme.radius + 1, 8)
        color: Theme.material ? "transparent" : Theme.fieldBg
        border.width: Theme.material || Theme.fluent ? 1 : 0
        border.color: Theme.material ? (Theme.dark ? "#938f99" : "#79747e") : Theme.border
        clip: true
        Row {
            id: segRow
            x: Theme.material ? 0 : 2; anchors.verticalCenter: parent.verticalCenter
            Repeater {
                model: sg.options
                Rectangle {
                    id: seg
                    required property var modelData
                    required property int index
                    readonly property bool on: sg.value === modelData.v
                    width: segText.implicitWidth + (Theme.material && on ? 44 : 26); height: sg.height - (Theme.material ? 0 : 4)
                    radius: Theme.material ? 0 : sg.radius - 2
                    readonly property color fillColor: on ? (Theme.material ? Theme.selected : Theme.apple || Theme.fluent ? (Theme.dark ? Qt.rgba(1, 1, 1, 0.16) : "white") : Theme.selected)
                         : sm.containsMouse ? Theme.hover : "transparent"
                    color: Theme.material ? "transparent" : fillColor
                    // Material: the end segments follow the pill's round ends.
                    Item {
                        visible: Theme.material
                        anchors.fill: parent
                        readonly property bool first: seg.index === 0
                        readonly property bool last: seg.index === sg.options.length - 1
                        Rectangle { anchors.fill: parent; radius: parent.first || parent.last ? height / 2 : 0; color: seg.fillColor }
                        Rectangle { visible: parent.first && !parent.last; anchors { right: parent.right; top: parent.top; bottom: parent.bottom } width: parent.width / 2; color: seg.fillColor }
                        Rectangle { visible: parent.last && !parent.first; anchors { left: parent.left; top: parent.top; bottom: parent.bottom } width: parent.width / 2; color: seg.fillColor }
                    }
                    border.width: on && (Theme.apple || Theme.fluent) && !Theme.dark ? 0.5 : 0
                    border.color: Qt.rgba(0, 0, 0, 0.12)
                    Rectangle { visible: Theme.material && seg.index > 0; width: 1; height: parent.height + 4; y: -2; color: sg.border.color }
                    Rectangle {
                        visible: Theme.fluent && seg.on
                        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter; bottomMargin: 2 }
                        width: 14; height: 3; radius: 1.5; color: Theme.accent
                    }
                    Row {
                        anchors.centerIn: parent; spacing: 6
                        Icon { visible: Theme.material && seg.on; anchors.verticalCenter: parent.verticalCenter; name: "check"; size: 14 }
                        Text {
                            id: segText
                            anchors.verticalCenter: parent.verticalCenter
                            text: seg.modelData.t
                            color: Theme.fg
                            font.family: Theme.font; font.pointSize: Theme.fontSize - 1
                            font.weight: seg.on ? Font.DemiBold : Font.Normal
                        }
                    }
                    MouseArea { id: sm; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: sg.picked(seg.modelData.v) }
                }
            }
        }
    }

    // Miniature of each look, drawn with its own palette and shapes.
    component ThemeCard: Column {
        id: tc
        property string look: "gnome"
        property string label: ""
        property bool selected: false
        signal clicked()
        spacing: 8
        readonly property bool dk: Theme.dark
        readonly property var pal: ({
            gnome:    { win: dk ? "#222226" : "#fafafb", side: dk ? "#2e2e32" : "#ebebed", acc: "#3584e4", r: 6,  tile: 4, sel: dk ? "#3a3a3e" : "#dcdcdf" },
            apple:    { win: dk ? "#1e1e1e" : "#ffffff", side: dk ? "#2c2c2e" : "#f0f0f2", acc: "#fa2d48", r: 8,  tile: 3, sel: dk ? "#3a3a3c" : "#e2e2e6" },
            material: { win: dk ? "#1d1a22" : "#fdf7fd", side: dk ? "#26222d" : "#f1ebf6", acc: dk ? "#d0bcff" : "#6750a4", r: 12, tile: 6, sel: dk ? "#4a4458" : "#e8def8" },
            fluent:   { win: dk ? "#202020" : "#f3f3f3", side: dk ? "#202020" : "#f3f3f3", acc: dk ? "#60cdff" : "#005fb8", r: 4,  tile: 3, sel: dk ? "#2d2d2d" : "#e9e9e9" }
        })[look]
        Rectangle {
            width: tc.width; height: Math.round(tc.width * 0.66)
            radius: 10
            color: tc.pal.win
            clip: true
            // border drawn on top, so the miniature never covers it
            Rectangle {
                z: 2; anchors.fill: parent; radius: parent.radius; color: "transparent"
                border.width: tc.selected ? 3 : 1
                border.color: tc.selected ? Theme.accent : Theme.border
            }
            // sidebar
            Rectangle {
                x: tc.look === "apple" ? 5 : 0; y: tc.look === "apple" ? 5 : 0
                width: parent.width * 0.3; height: parent.height - (tc.look === "apple" ? 10 : 0)
                radius: tc.look === "apple" ? 5 : 0
                color: tc.pal.side
                Row {
                    visible: tc.look === "apple"
                    x: 5; y: 5; spacing: 3
                    Repeater { model: ["#ff5f57", "#febc2e", "#28c840"]; Rectangle { required property string modelData; width: 5; height: 5; radius: 2.5; color: modelData } }
                }
                Column {
                    x: 4; y: 16; width: parent.width - 8; spacing: 3
                    Repeater {
                        model: 4
                        Rectangle {
                            required property int index
                            width: parent.width; height: 8; radius: tc.look === "material" ? 4 : 2
                            color: index === 0 ? tc.pal.sel : "transparent"
                            Rectangle { visible: tc.look === "fluent" && index === 0; width: 2; height: 4; y: 2; radius: 1; color: tc.pal.acc }
                            Rectangle { x: 5; y: 3; width: parent.width * 0.55; height: 2; radius: 1; color: tc.look === "apple" && index === 0 ? tc.pal.acc : Qt.rgba(0.5, 0.5, 0.5, 0.6) }
                        }
                    }
                }
            }
            // content: Fluent puts it on a layer with a rounded corner
            Rectangle {
                x: parent.width * 0.3 + (tc.look === "apple" ? 5 : 0); y: tc.look === "fluent" ? 8 : 0
                width: parent.width - x; height: parent.height - y
                radius: tc.look === "fluent" ? 4 : 0
                color: tc.look === "fluent" ? (tc.dk ? "#272727" : "#f9f9f9") : "transparent"
                Grid {
                    x: 8; y: 10; columns: 3; spacing: 5
                    Repeater {
                        model: 6
                        Rectangle {
                            required property int index
                            width: (tc.width * 0.7 - 30) / 3; height: width; radius: tc.pal.tile
                            color: Qt.hsla((index * 0.13 + 0.55) % 1, 0.45, tc.dk ? 0.42 : 0.7, 1)
                        }
                    }
                }
                // play button in the look's shape
                Rectangle {
                    anchors { right: parent.right; bottom: parent.bottom; margins: 7 }
                    width: 16; height: 16
                    radius: tc.look === "material" ? 5 : 8
                    color: tc.look === "apple" ? "transparent" : tc.pal.acc
                    Icon { anchors.centerIn: parent; name: "play"; size: tc.look === "apple" ? 12 : 9; color: tc.look === "apple" ? tc.pal.acc : (tc.look === "material" && tc.dk) || (tc.look === "fluent" && tc.dk) ? "#1c1b1f" : "white" }
                }
            }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: tc.clicked() }
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: tc.label
            color: tc.selected ? Theme.accentFg : Theme.fg
            font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: tc.selected ? Font.DemiBold : Font.Normal
        }
    }
}
