sub init()
    m.top.functionName = "RunLacartoonsTask"
end sub

function SafeText(v as Dynamic) as String
    if v = invalid then return ""
    if GetInterface(v, "ifString") <> invalid then return v
    if GetInterface(v, "ifInt") <> invalid then return v.ToStr()
    return FormatJson(v).Trim()
end function

function SafeNumStr(v as Dynamic) as String
    if v = invalid then return ""
    if GetInterface(v, "ifString") <> invalid then return v.Trim()
    if GetInterface(v, "ifInt") <> invalid then return v.ToStr()
    if GetInterface(v, "ifFloat") <> invalid or GetInterface(v, "ifDouble") <> invalid
        return Int(v).ToStr()
    end if
    return ""
end function

function UrlEnc(s as String) as String
    out = ""
    for i = 1 to Len(s)
        c = Mid(s, i, 1)
        code = Asc(c)
        if (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or c = "-" or c = "_" or c = "."
            out = out + c
        else if c = " "
            out = out + "+"
        else
            out = out + "%" + Right("0" + StrI(code, 16), 2).Trim()
        end if
    end for
    return out
end function

function StripTags(html as String) as String
    rx = CreateObject("roRegex", "<[^>]+>", "s")
    txt = rx.ReplaceAll(html, " ")
    txt = txt.Replace("&amp;", "&").Replace("&quot;", Chr(34)).Replace("&#39;", "'").Replace("&nbsp;", " ")
    txt = txt.Replace(Chr(10), " ").Replace(Chr(13), " ")
    rxSp = CreateObject("roRegex", "\s+", "")
    return rxSp.ReplaceAll(txt, " ").Trim()
end function

function FetchHtml(url as String) as String
    return FetchHtmlWithRef(url, "https://www.lacartoons.com/")
end function

function FetchHtmlWithRef(url as String, ref as String) as String
    http = CreateObject("roUrlTransfer")
    if http = invalid then return ""
    port = CreateObject("roMessagePort")
    http.SetMessagePort(port)
    http.SetCertificatesFile("common:/certs/ca-bundle.crt")
    http.InitClientCertificates()
    http.EnableEncodings(true)
    http.AddHeader("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
    http.AddHeader("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
    http.AddHeader("Accept-Language", "es-MX,es;q=0.9,en;q=0.8")
    if ref <> "" then http.AddHeader("Referer", ref)
    http.SetUrl(url)
    if not http.AsyncGetToString() then return ""
    ev = wait(6000, port)
    if type(ev) = "roUrlEvent" and ev.GetResponseCode() >= 200 and ev.GetResponseCode() < 300
        return ev.GetString()
    end if
    http.AsyncCancel()
    return ""
end function

function LoadTmdbPosterCache() as Object
    fs = CreateObject("roFileSystem")
    if fs.Exists("tmp:/noris_lac_tvmaze.json")
        raw = ReadAsciiFile("tmp:/noris_lac_tvmaze.json")
        if raw <> ""
            parsed = ParseJSON(raw)
            if type(parsed) = "roAssociativeArray" then return parsed
        end if
    end if
    return {}
end function

sub SaveTmdbPosterCache(cache as Object)
    WriteAsciiFile("tmp:/noris_lac_tvmaze.json", FormatJson(cache))
end sub

function EnrichWithTvMazeAddon(title as String, origTitle as String, tmdbId as String, cache as Object) as Object
    cacheKey = LCase(origTitle)
    if cacheKey = "" then cacheKey = LCase(title)
    if cacheKey <> "" and cache[cacheKey] <> invalid
        return cache[cacheKey]
    end if

    info = { poster: "", synopsis: "", tmdbId: tmdbId }
    qUse = origTitle
    if qUse = "" then qUse = title
    if qUse <> ""
        tUrl = "https://api.tvmaze.com/singlesearch/shows?q=" + UrlEnc(qUse)
        raw = FetchHtmlWithRef(tUrl, "https://www.tvmaze.com/")
        if raw <> ""
            data = ParseJSON(raw)
            if type(data) = "roAssociativeArray" and type(data.image) = "roAssociativeArray"
                pUrl = SafeText(data.image.original)
                if pUrl = "" then pUrl = SafeText(data.image.medium)
                if pUrl <> "" then info.poster = pUrl
            end if
        end if
    end if

    if info.poster <> "" and cacheKey <> ""
        cache[cacheKey] = info
    end if
    return info
end function

sub RunLacartoonsTask()
    op = SafeText(m.top.operation)
    if op = "catalog"
        RunLacartoonsCatalog()
    else if op = "episodes"
        RunLacartoonsEpisodes()
    else if op = "resolve"
        RunLacartoonsResolve()
    end if
end sub

sub RunLacartoonsCatalog()
    catFilter = LCase(SafeText(m.top.categoryFilter))
    query = LCase(SafeText(m.top.searchQuery).Trim())
    raw = ReadAsciiFile("pkg:/data/lacartoons_catalog.json")
    parsed = ParseJSON(raw)
    items = []
    tmdbCache = LoadTmdbPosterCache()
    liveFetchBudget = 6

    if parsed <> invalid and parsed.series <> invalid
        for each s in parsed.series
            sCat = LCase(SafeText(s.cat))
            sTitle = SafeText(s.title)
            sOrig = SafeText(s.originalTitle)
            sNet = SafeText(s.network)
            sTmdb = SafeText(s.tmdbId)
            sJk = SafeText(s.jkSlug)
            matchCat = (catFilter = "" or catFilter = "all" or sCat = catFilter)
            matchQ = (query = "" or Instr(1, LCase(sTitle + " " + sOrig + " " + sNet), query) > 0)
            if matchCat and matchQ
                sId = SafeText(s.id)
                poster = SafeText(s.poster)
                syn = SafeText(s.synopsis)
                cKey = LCase(sOrig)
                if cKey = "" then cKey = LCase(sTitle)
                if tmdbCache[cKey] <> invalid
                    addonInfo = tmdbCache[cKey]
                    if SafeText(addonInfo.poster) <> "" then poster = SafeText(addonInfo.poster)
                else if liveFetchBudget > 0
                    liveFetchBudget = liveFetchBudget - 1
                    addonInfo = EnrichWithTvMazeAddon(sTitle, sOrig, sTmdb, tmdbCache)
                    if SafeText(addonInfo.poster) <> "" then poster = SafeText(addonInfo.poster)
                end if
                items.Push({
                    id: "lac_" + sId + "_" + sTmdb,
                    contentId: "lac_" + sId + "_" + sTmdb,
                    lacSerieId: sId,
                    tmdbId: sTmdb,
                    jkSlug: sJk,
                    searchQuery: SafeText(s.searchQuery),
                    originalTitle: sOrig,
                    name: sTitle + " [" + sNet + "]",
                    cleanTitle: sTitle,
                    posterUrl: poster,
                    showPosterUrl: poster,
                    synopsis: syn,
                    releaseYear: SafeText(s.year),
                    genreName: sNet + " · Español Latino",
                    kind: "series",
                    programType: "teleplay",
                    videoCodec: "H.264/AVC",
                    resolution: "1080p Latino",
                    _isLacartoons: true
                })
            end if
        end for
    end if

    SaveTmdbPosterCache(tmdbCache)
    m.top.result = { ok: (items.Count() > 0), items: items }
end sub

sub RunLacartoonsEpisodes()
    sId = SafeText(m.top.serieId)
    sTmdb = SafeText(m.top.tmdbId)
    sJk = SafeText(m.top.jkSlug)
    sTitle = SafeText(m.top.serieTitle)
    sOrig = SafeText(m.top.originalTitle)
    seasons = []
    seasonMap = {}
    seasonOrder = []

    tmdbCache = LoadTmdbPosterCache()
    addonInfo = EnrichWithTvMazeAddon(sTitle, sOrig, sTmdb, tmdbCache)
    SaveTmdbPosterCache(tmdbCache)

    html = ""
    if sId <> ""
        html = FetchHtml("https://www.lacartoons.com/serie/" + sId)
        if html <> "" and sTitle <> ""
            firstWord = LCase(sTitle.Split(" ")[0])
            if Len(firstWord) >= 3 and Instr(1, LCase(Left(html, 4000)), firstWord) = 0
                html = ""
            end if
        end if
    end if
    if html = "" and sTitle <> ""
        sHtml = FetchHtml("https://www.lacartoons.com/?utf8=%E2%9C%93&Titulo=" + UrlEnc(sTitle))
        if sHtml <> ""
            mSearchId = CreateObject("roRegex", "href=" + Chr(34) + "/serie/([0-9]+)" + Chr(34), "i").Match(sHtml)
            if mSearchId.Count() > 1
                sId = SafeText(mSearchId[1])
                html = FetchHtml("https://www.lacartoons.com/serie/" + sId)
            end if
        end if
    end if

    if html <> ""
        rxEpLink = CreateObject("roRegex", "href=" + Chr(34) + "(/serie/capitulo/[0-9]+[^" + Chr(34) + "]*)" + Chr(34) + "[^>]*>([\s\S]*?)</a>", "i")
        allMatches = rxEpLink.MatchAll(html)
        seenPaths = {}
        globalEpNum = 0
        for each mEp in allMatches
            if mEp.Count() > 2
                epPath = SafeText(mEp[1]).Replace("&amp;", "&")
                epLabel = StripTags(SafeText(mEp[2]))
                if epPath <> "" and seenPaths[epPath] = invalid and (Instr(1, LCase(epLabel), "capitulo") > 0 or Instr(1, LCase(epLabel), "episodio") > 0)
                    seenPaths[epPath] = true
                    globalEpNum = globalEpNum + 1
                    sNumStr = "1"
                    mT = CreateObject("roRegex", "[?&]t=([0-9]+)", "i").Match(epPath)
                    if mT.Count() > 1 then sNumStr = SafeText(mT[1])
                    if seasonMap[sNumStr] = invalid
                        seasonMap[sNumStr] = []
                        seasonOrder.Push(sNumStr)
                    end if
                    epIdx = seasonMap[sNumStr].Count() + 1
                    seasonMap[sNumStr].Push({
                        id: "lacep_" + sNumStr + "_" + epIdx.ToStr(),
                        contentId: "lacep_" + sNumStr + "_" + epIdx.ToStr(),
                        name: epLabel,
                        cleanTitle: sTitle,
                        originalTitle: sOrig,
                        tmdbId: sTmdb,
                        jkSlug: sJk,
                        posterUrl: SafeText(addonInfo.poster),
                        showPosterUrl: SafeText(addonInfo.poster),
                        episodeUrl: "https://www.lacartoons.com" + epPath,
                        seasonNumber: sNumStr,
                        episodeNumber: epIdx.ToStr(),
                        globalEpisode: globalEpNum.ToStr(),
                        videoCodec: "H.264/AVC",
                        resolution: "1080p Latino",
                        _isLacartoonsEp: true
                    })
                end if
            end if
        end for
        for each sKey in seasonOrder
            seasons.Push({
                key: sKey,
                name: "Temporada " + sKey + " (LACartoons Directo)",
                episodes: seasonMap[sKey]
            })
        end for
    end if

    if seasons.Count() = 0
        qTvm = sOrig
        if qTvm = "" then qTvm = sTitle
        if qTvm <> ""
            tvmRaw = FetchHtmlWithRef("https://api.tvmaze.com/singlesearch/shows?q=" + UrlEnc(qTvm) + "&embed=episodes", "https://www.tvmaze.com/")
            if tvmRaw <> ""
                tvmData = ParseJSON(tvmRaw)
                if type(tvmData) = "roAssociativeArray" and type(tvmData._embedded) = "roAssociativeArray" and type(tvmData._embedded.episodes) = "roArray"
                    globalEp = 0
                    for each epObj in tvmData._embedded.episodes
                        if type(epObj) = "roAssociativeArray"
                            sNumStr = SafeNumStr(epObj.season)
                            eNoStr = SafeNumStr(epObj.number)
                            if sNumStr <> "" and eNoStr <> ""
                                globalEp = globalEp + 1
                                if seasonMap[sNumStr] = invalid
                                    seasonMap[sNumStr] = []
                                    seasonOrder.Push(sNumStr)
                                end if
                                eName = SafeText(epObj.name)
                                if eName = "" then eName = "Capítulo " + eNoStr
                                ePoster = SafeText(addonInfo.poster)
                                if type(epObj.image) = "roAssociativeArray" and SafeText(epObj.image.medium) <> ""
                                    ePoster = SafeText(epObj.image.medium)
                                end if
                                seasonMap[sNumStr].Push({
                                    id: "lactvm_" + sNumStr + "_" + eNoStr,
                                    contentId: "lactvm_" + sNumStr + "_" + eNoStr,
                                    name: "Capítulo " + eNoStr + " - " + eName,
                                    cleanTitle: sTitle,
                                    originalTitle: sOrig,
                                    tmdbId: sTmdb,
                                    jkSlug: sJk,
                                    posterUrl: ePoster,
                                    showPosterUrl: ePoster,
                                    episodeUrl: "",
                                    seasonNumber: sNumStr,
                                    episodeNumber: eNoStr,
                                    globalEpisode: globalEp.ToStr(),
                                    videoCodec: "H.264/AVC",
                                    resolution: "1080p Latino",
                                    _isLacartoonsEp: true
                                })
                            end if
                        end if
                    end for
                    for each sKey in seasonOrder
                        seasons.Push({
                            key: sKey,
                            name: "Temporada " + sKey + " (Español Latino)",
                            episodes: seasonMap[sKey]
                        })
                    end for
                end if
            end if
        end if
    end if

    m.top.result = {
        ok: (seasons.Count() > 0),
        seasons: seasons,
        serieTitle: sTitle,
        tmdbId: sTmdb,
        jkSlug: sJk,
        enrichedPoster: SafeText(addonInfo.poster),
        enrichedSynopsis: SafeText(addonInfo.synopsis)
    }
end sub

sub RunLacartoonsResolve()
    epUrl = SafeText(m.top.episodeUrl)
    sTmdb = SafeText(m.top.tmdbId)
    sJk = SafeText(m.top.jkSlug)
    sNum = m.top.seasonNumber
    if sNum < 1 then sNum = 1
    eNum = m.top.episodeNumber
    if eNum < 1 then eNum = 1
    directStream = ""
    streamRef = "https://www.lacartoons.com/"

    if sJk = "" and epUrl <> ""
        html = FetchHtml(epUrl)
        if html <> ""
            rxOk = CreateObject("roRegex", "((?:https?:)?//(?:www\.|m\.)?ok\.ru/videoembed/[0-9A-Za-z_-]+)", "i")
            mOk = rxOk.Match(html)
            if mOk.Count() > 1
                okUrl = SafeText(mOk[1])
                if Left(okUrl, 2) = "//" then okUrl = "https:" + okUrl
                okHtml = FetchHtmlWithRef(okUrl, "https://www.lacartoons.com/")
                if okHtml <> ""
                    cleanOk = okHtml.Replace("&quot;", Chr(34)).Replace("&amp;", "&").Replace("&", "&").Replace("u0026", "&").Replace("\/", "/")
                    mHls = CreateObject("roRegex", Chr(34) + "(?:hlsManifestUrl|ondemandHls)" + Chr(34) + "\s*:\s*" + Chr(34) + "(https?://[^" + Chr(34) + "]+)" + Chr(34), "i").Match(cleanOk)
                    if mHls.Count() > 1
                        directStream = SafeText(mHls[1])
                        streamRef = "https://ok.ru/"
                    else
                        mMp4 = CreateObject("roRegex", Chr(34) + "name" + Chr(34) + "\s*:\s*" + Chr(34) + "(?:full|hd|sd|low)" + Chr(34) + "[^}]*" + Chr(34) + "url" + Chr(34) + "\s*:\s*" + Chr(34) + "(https?://[^" + Chr(34) + "]+)" + Chr(34), "i").Match(cleanOk)
                        if mMp4.Count() > 1
                            directStream = SafeText(mMp4[1])
                            streamRef = "https://ok.ru/"
                        end if
                    end if
                end if
            end if

            rxDirect = CreateObject("roRegex", "(https?://[^" + Chr(34) + "'\s<>]+?\.(?:mp4|m3u8)(?:\?[^" + Chr(34) + "'\s<>]*)?)", "i")
            if directStream = ""
                mDir = rxDirect.Match(html)
                if mDir.Count() > 1 then directStream = SafeText(mDir[1])
            end if

            if directStream = ""
                rxSv = CreateObject("roRegex", "((?:https?:)?//(?:www\.)?sendvid\.com/embed/[A-Za-z0-9]+)", "i")
                mSv = rxSv.Match(html)
                if mSv.Count() > 1
                    svUrl = SafeText(mSv[1])
                    if Left(svUrl, 2) = "//" then svUrl = "https:" + svUrl
                    svHtml = FetchHtmlWithRef(svUrl, "https://www.lacartoons.com/")
                    mSvMp4 = rxDirect.Match(svHtml)
                    if mSvMp4.Count() > 1
                        directStream = SafeText(mSvMp4[1])
                        streamRef = "https://sendvid.com/"
                    end if
                end if
            end if
        end if
    end if

    m.top.result = {
        ok: (directStream <> ""),
        url: directStream,
        referer: streamRef,
        tmdbId: sTmdb,
        jkSlug: sJk,
        seasonNumber: sNum,
        episodeNumber: eNum,
        serieTitle: SafeText(m.top.serieTitle),
        originalTitle: SafeText(m.top.originalTitle)
    }
end sub
