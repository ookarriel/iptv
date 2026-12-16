sub init()
    m.top.functionName = "RunM3UTask"
end sub

function SafeText(v as Dynamic) as String
    if v = invalid then return ""
    if GetInterface(v, "ifString") <> invalid then return v
    if GetInterface(v, "ifInt") <> invalid then return v.ToStr()
    return FormatJson(v)
end function

function LoadCableJson() as Object
    raw = ReadAsciiFile("pkg:/data/cable_premium.json")
    if raw = "" then return { all: [] }
    parsed = ParseJSON(raw)
    if parsed = invalid then return { all: [] }
    return parsed
end function

function ResolveTvPlusSlug(slug as String) as String
    if slug = "" then return ""
    pageUrl = "https://www.tvplusgratis.org/" + slug + "-en-vivo.php"
    for each corePrefix in ["live", "live2", "live3"]
        bridgeUrl = "https://www.tvplusgratis.org/" + corePrefix + "/core.php?canal=" + slug
        html = FetchUrlTextWithRef(bridgeUrl, pageUrl)
        if html <> ""
            rxIframe = CreateObject("roRegex", "<iframe[^>]+src=[" + Chr(34) + "'](https://deportes\.ksdjugfssddeports\.com/stream\.php\?[^" + Chr(34) + "']+)[" + Chr(34) + "']", "i")
            mIf = rxIframe.Match(html)
            if mIf.Count() > 1
                streamPage = SafeText(mIf[1]).Replace("&amp;", "&")
                sHtml = FetchUrlTextWithRef(streamPage, bridgeUrl)
                if sHtml <> ""
                    rxM3u = CreateObject("roRegex", "(https://deportes\.ksdjugfssddeports\.com/playlist/[0-9]+/index\.m3u8\?token=[A-Za-z0-9_-]+)", "i")
                    mPl = rxM3u.Match(sHtml.Replace("\/", "/"))
                    if mPl.Count() > 1
                        return SafeText(mPl[1])
                    end if
                end if
            end if
        end if
    end for
    return ""
end function

sub RunM3UTask()
    tvpSlug = SafeText(m.top.tvplusSlug).Trim()
    if tvpSlug <> ""
        resolvedUrl = ResolveTvPlusSlug(tvpSlug)
        m.top.result = { ok: (resolvedUrl <> ""), resolvedUrl: resolvedUrl, source: "tvplus" }
        return
    end if

    bucket = SafeText(m.top.cableBucket)
    query = LCase(SafeText(m.top.searchQuery).Trim())
    url = SafeText(m.top.playlistUrl).Trim()
    plName = SafeText(m.top.playlistName)
    portal = m.top.portalItems

    if query <> ""
        cableData = LoadCableJson()
        allCable = []
        if cableData.all <> invalid then allCable = cableData.all
        results = []
        seen = {}
        if portal <> invalid
            for each ch in portal
                nm = LCase(SafeText(ch.name))
                code = SafeText(ch.channelCode)
                if Instr(1, nm, query) > 0 and code <> "" and seen[code] = invalid
                    seen[code] = true
                    results.Push(ch)
                end if
            end for
        end if
        for each ch in allCable
            nm = LCase(SafeText(ch.name))
            code = SafeText(ch.channelCode)
            if Instr(1, nm, query) > 0 and code <> "" and seen[code] = invalid
                seen[code] = true
                results.Push(ch)
            end if
        end for
        m.top.result = { ok: true, items: results, source: "search" }
        return
    end if

    if bucket <> ""
        cableData = LoadCableJson()
        rawItems = []
        if cableData[bucket] <> invalid
            rawItems = cableData[bucket]
        else if cableData.all <> invalid
            rawItems = cableData.all
        end if
        enriched = []
        seenCodes = {}
        ' 1. Match each Cable Premium channel with the 1,083 portal channels:
        '    If present in the 1,083 working portal channels, use the portal channelCode directly as primary so it plays 100% reliably!
        for each item in rawItems
            copy = {}
            for each k in item
                copy[k] = item[k]
            end for
            hint = LCase(SafeText(item.portalMatchHint))
            if hint <> "" and portal <> invalid and portal.Count() > 0
                for each pch in portal
                    pName = LCase(SafeText(pch.name))
                    pCode = SafeText(pch.channelCode)
                    if Instr(1, pName, hint) > 0 and pCode <> ""
                        copy["channelCode"] = pCode
                        copy["portalFallbackCode"] = pCode
                        if SafeText(pch.showIconUrl) <> "" then copy["showIconUrl"] = SafeText(pch.showIconUrl)
                        seenCodes[pCode] = true
                        exit for
                    end if
                end for
            end if
            enriched.Push(copy)
        end for

        ' 2. If bucket is "novedades", also load Pluto TV Español 24/7 channels!
        if bucket = "novedades"
            for each pUrl in ["https://raw.githubusercontent.com/iptv-org/iptv/master/streams/mx_pluto.m3u", "https://raw.githubusercontent.com/iptv-org/iptv/master/streams/es_pluto.m3u"]
                body = FetchUrlText(pUrl)
                if body <> "" and (Instr(1, body, "#EXTM3U") > 0 or Instr(1, body, "#EXTINF") > 0)
                    plutoPart = ParseM3UText(body, "Pluto TV")
                    for each pItem in plutoPart
                        sUrl = SafeText(pItem.streamUrl)
                        if sUrl <> "" and seenCodes[sUrl] = invalid
                            seenCodes[sUrl] = true
                            enriched.Push(pItem)
                        end if
                    end for
                end if
            end for
        end if

        m.top.result = { ok: true, items: enriched, source: "cable" }
        return
    end if

    if url = ""
        m.top.result = { ok: false, items: [], source: "empty" }
        return
    end if

    urls = url.Split("|")
    allParsed = []
    seenUrls = {}
    for each u in urls
        cleanU = u.Trim()
        if cleanU <> ""
            body = FetchUrlText(cleanU)
            if body <> "" and (Instr(1, body, "#EXTM3U") > 0 or Instr(1, body, "#EXTINF") > 0)
                part = ParseM3UText(body, plName)
                for each pItem in part
                    sUrl = SafeText(pItem.streamUrl)
                    if sUrl <> "" and seenUrls[sUrl] = invalid
                        seenUrls[sUrl] = true
                        allParsed.Push(pItem)
                    end if
                end for
            end if
        end if
    end for

    m.top.result = { ok: (allParsed.Count() > 0), items: allParsed, source: "m3u" }
end sub

function FetchUrlText(url as String) as String
    return FetchUrlTextWithRef(url, "")
end function

function FetchUrlTextWithRef(url as String, ref as String) as String
    http = CreateObject("roUrlTransfer")
    if http = invalid then return ""
    port = CreateObject("roMessagePort")
    http.SetMessagePort(port)
    http.SetCertificatesFile("common:/certs/ca-bundle.crt")
    http.InitClientCertificates()
    http.EnableEncodings(true)
    http.AddHeader("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0.0.0 Safari/537.36")
    if ref <> "" then http.AddHeader("Referer", ref)
    http.SetUrl(url)
    if not http.AsyncGetToString() then return ""
    ev = wait(8000, port)
    if type(ev) = "roUrlEvent" and ev.GetResponseCode() >= 200 and ev.GetResponseCode() < 300
        return ev.GetString()
    end if
    http.AsyncCancel()
    return ""
end function

function ParseM3UText(raw as String, defaultGroup as String) as Object
    items = []
    lines = raw.Split(Chr(10))
    curName = ""
    curLogo = ""
    idx = 0
    for each rawLine in lines
        line = rawLine.Replace(Chr(13), "").Trim()
        if Left(line, 7) = "#EXTINF"
            curLogo = ExtractAttr(line, "tvg-logo")
            commaPos = Instr(1, line, ",")
            if commaPos > 0
                curName = Mid(line, commaPos + 1).Trim()
            else
                curName = defaultGroup
            end if
        else if Left(line, 7) = "http://" or Left(line, 8) = "https://"
            lowName = LCase(curName + " " + line)
            if Instr(1, lowName, "2160p") = 0 and Instr(1, lowName, "4k") = 0 and Instr(1, lowName, "uhd") = 0
                idx = idx + 1
                if curName = "" then curName = defaultGroup + " #" + idx.ToStr()
                logo = curLogo
                if logo = "" or (Left(logo, 7) <> "http://" and Left(logo, 8) <> "https://")
                    logo = "pkg:/images/cats/cat_pluto.png"
                end if
                items.Push({
                    id: "pluto_" + idx.ToStr(),
                    name: curName,
                    channelCode: "DIRECT:" + line,
                    streamUrl: line,
                    showIconUrl: logo,
                    posterUrl: logo
                })
            end if
            curName = ""
            curLogo = ""
            if items.Count() >= 300 then exit for
        end if
    end for
    return items
end function

function ExtractAttr(line as String, attr as String) as String
    key = attr + "=" + Chr(34)
    p = Instr(1, line, key)
    if p <= 0 then return ""
    startPos = p + Len(key)
    rest = Mid(line, startPos)
    endPos = Instr(1, rest, Chr(34))
    if endPos <= 1 then return ""
    return Left(rest, endPos - 1)
end function
