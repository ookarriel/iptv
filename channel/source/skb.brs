' ============================================================================
'  Buscador con teclado en pantalla, botones grandes (estilo Netflix/YouTube).
'  Se dibuja como overlay sobre HomeScreen y captura las teclas del control.
' ============================================================================

function SkbChars(s as String) as Object
    out = []
    for i = 0 to Len(s) - 1
        out.Push(Mid(s, i + 1, 1))
    end for
    return out
end function

function SkbRect(parent as Object, x as Integer, y as Integer, w as Integer, h as Integer, col as String) as Object
    r = parent.CreateChild("Rectangle")
    r.width = w
    r.height = h
    r.translation = [x, y]
    r.color = col
    return r
end function

function SkbLabel(parent as Object, x as Integer, y as Integer, w as Integer, h as Integer, txt as String, size as Integer, bold as Boolean, col as String) as Object
    l = parent.CreateChild("Label")
    l.text = txt
    l.font = ThemeFont(size, bold)
    l.color = col
    l.translation = [x, y]
    l.width = w
    l.height = h
    l.vertAlign = "center"
    l.horizAlign = "left"
    return l
end function

sub ShowSearchKeyboard(context as String, title as String, initial as Dynamic, kind as String)
    if m.searchPanel <> invalid then CloseSearchKeyboard(true)
    m.skbContext = context
    m.skbKind = kind
    m.skbTitle = title
    initText = SafeStr(initial)
    m.skbQuery = initText.Trim()
    m.skbRow = 1
    m.skbCol = 0
    BuildSearchPanel()
    m.top.SetFocus(true)
end sub

sub BuildSearchPanel()
    PX = 430
    PY = 60
    PW = 1360
    PH = 960
    KX = 50
    KY = 270
    KW = 1260
    GAP = 10
    KEYH = 74
    ROWSTEP = 84
    KEYW = Int((KW - 9 * GAP) / 10)

    root = m.top.CreateChild("Group")
    m.searchPanel = root

    shade = root.CreateChild("Rectangle")
    shade.width = 1920
    shade.height = 1080
    shade.color = "0x000000E6"

    panel = root.CreateChild("Group")
    panel.translation = [PX, PY]

    SkbRect(panel, 0, 0, PW, PH, "0x141414FF")
    SkbRect(panel, 0, 0, PW, 6, "0xE50914FF")

    SkbLabel(panel, 50, 26, PW - 100, 56, m.skbTitle, 44, true, "0xF8FAFCFF")
    SkbLabel(panel, 50, 90, PW - 100, 30, "Usa las flechas y OK para elegir. Back para salir.", 20, false, "0xB3B3B3FF")

    ' caja de texto
    SkbRect(panel, 50, 140, KW + 10, 100, "0xE50914FF")
    SkbRect(panel, 55, 145, KW, 90, "0x0A0A0AFF")
    m.skbQueryLabel = SkbLabel(panel, 76, 145, KW - 44, 90, "", 40, true, "0xF8FAFCFF")

    ' teclado
    kb = panel.CreateChild("Group")
    kb.translation = [KX, KY]

    ' resaltado (detras de las teclas)
    m.skbHighlight = SkbRect(kb, 0, 0, KEYW + 8, KEYH + 8, "0xE50914FF")

    m.skbRowsData = []

    rows = [
        SkbChars("1234567890"),
        SkbChars("QWERTYUIOP"),
        SkbChars("ASDFGHJKLÑ"),
        SkbChars("ZXCVBNM.,-")
    ]

    rowIdx = 0
    for each chars in rows
        rowArr = []
        for c = 0 to chars.Count() - 1
            ch = chars[c]
            x = c * (KEYW + GAP)
            y = rowIdx * ROWSTEP
            SkbRect(kb, x, y, KEYW, KEYH, "0x1F1F1FFF")
            lbl = SkbLabel(kb, x, y, KEYW, KEYH, ch, 34, true, "0xF8FAFCFF")
            lbl.horizAlign = "center"
            rowArr.Push({ ch: ch, action: "char", x: x, y: y, w: KEYW, h: KEYH })
        end for
        m.skbRowsData.Push(rowArr)
        rowIdx = rowIdx + 1
    end for

    ' fila de acciones
    acts = [
        { action: "space",  label: "ESPACIO", w: 520, col: "0x1F1F1FFF" },
        { action: "del",    label: "BORRAR",  w: 230, col: "0x1F1F1FFF" },
        { action: "search", label: "BUSCAR",  w: 250, col: "0xE50914FF" },
        { action: "cancel", label: "SALIR",   w: 230, col: "0x7F1D1DFF" }
    ]
    rowArr = []
    ax = 0
    y = rowIdx * ROWSTEP
    for each a in acts
        SkbRect(kb, ax, y, a.w, KEYH, a.col)
        lbl = SkbLabel(kb, ax, y, a.w, KEYH, a.label, 30, true, "0xFFFFFFFF")
        lbl.horizAlign = "center"
        rowArr.Push({ ch: "", action: a.action, x: ax, y: y, w: a.w, h: KEYH })
        ax = ax + a.w + GAP
    end for
    m.skbRowsData.Push(rowArr)

    SkbLabel(panel, 50, 720, KW, 30, "Flechas: mover    ·    OK: elegir    ·    Back: salir", 20, false, "0x808080FF")

    UpdateSearchHighlight()
end sub

sub RefreshSearchText()
    if m.searchPanel = invalid then return
    if m.skbQueryLabel = invalid then return
    if m.skbQuery = "" then
        m.skbQueryLabel.text = "Escribe aquí…"
        m.skbQueryLabel.color = "0x808080FF"
    else
        m.skbQueryLabel.text = m.skbQuery
        m.skbQueryLabel.color = "0xF8FAFCFF"
    end if
end sub

sub UpdateSearchHighlight()
    if m.searchPanel = invalid then return
    if m.skbRowsData = invalid then return
    row = m.skbRowsData[m.skbRow]
    if row = invalid then return
    if m.skbCol < 0 or m.skbCol > row.Count() - 1 then return
    it = row[m.skbCol]
    hl = m.skbHighlight
    hl.translation = [it.x - 4, it.y - 4]
    hl.width = it.w + 8
    hl.height = it.h + 8
    hl.visible = true
    RefreshSearchText()
end sub

sub MoveSearchRow(delta as Integer)
    nr = m.skbRow + delta
    if nr < 0 or nr > m.skbRowsData.Count() - 1 then return
    m.skbRow = nr
    maxc = m.skbRowsData[m.skbRow].Count() - 1
    if m.skbCol > maxc then m.skbCol = maxc
    if m.skbCol < 0 then m.skbCol = 0
    UpdateSearchHighlight()
end sub

sub ActivateSearchKey(it as Object)
    if it = invalid then return
    action = SafeStr(it.action)
    if action = "char" then
        if Len(m.skbQuery) < 40 then m.skbQuery = m.skbQuery + SafeStr(it.ch)
        RefreshSearchText()
    else if action = "space" then
        if Len(m.skbQuery) < 40 then m.skbQuery = m.skbQuery + " "
        RefreshSearchText()
    else if action = "del" then
        if Len(m.skbQuery) > 0 then m.skbQuery = Left(m.skbQuery, Len(m.skbQuery) - 1)
        RefreshSearchText()
    else if action = "search" then
        SubmitSearchKeyboard()
    else if action = "cancel" then
        CloseSearchKeyboard(true)
    end if
end sub

function HandleSearchKey(key as String) as Boolean
    if m.searchPanel = invalid then return false
    if key = "back" then
        CloseSearchKeyboard(true)
        return true
    else if key = "left" then
        m.skbCol = m.skbCol - 1
        if m.skbCol < 0 then m.skbCol = m.skbRowsData[m.skbRow].Count() - 1
        UpdateSearchHighlight()
        return true
    else if key = "right" then
        m.skbCol = m.skbCol + 1
        if m.skbCol > m.skbRowsData[m.skbRow].Count() - 1 then m.skbCol = 0
        UpdateSearchHighlight()
        return true
    else if key = "up" then
        MoveSearchRow(-1)
        return true
    else if key = "down" then
        MoveSearchRow(1)
        return true
    else if key = "OK" or key = "play" then
        row = m.skbRowsData[m.skbRow]
        ActivateSearchKey(row[m.skbCol])
        return true
    end if
    return true
end function

sub SubmitSearchKeyboard()
    term = SafeStr(m.skbQuery).Trim()
    ctx = SafeStr(m.skbContext)
    kind = SafeStr(m.skbKind)
    if Len(term) = 0 then
        CloseSearchKeyboard(true)
        return
    end if
    CloseSearchKeyboard(false)
    if ctx = "live" then
        RunLiveChannelSearch(term)
    else if ctx = "section" then
        RunSectionSearch(kind, term)
    else
        for i = 0 to m.NAV.Count() - 1
            if m.NAV[i].id = "search" then m.navIdx = i
        end for
        RunSearch(term)
    end if
end sub

sub CloseSearchKeyboard(cancel as Boolean)
    if m.searchPanel <> invalid then
        m.top.RemoveChild(m.searchPanel)
    end if
    m.searchPanel = invalid
    m.skbRowsData = invalid
    m.skbHighlight = invalid
    m.skbQueryLabel = invalid
    m.skbQuery = ""
    m.top.SetFocus(true)
end sub
