#if canImport(WebKit)
import Foundation
import WebKit

// Two catalogs render the search and season menus in JavaScript. Read only
// the site's own result controls. Playback stays with AVPlayer.
@MainActor
final class ScreenPage: NSObject, WKNavigationDelegate {
  private let view: WKWebView
  private let server: ViewingServer
  private var failed: Problem?
  private static var slots = 0

  private init(on server:ViewingServer) {
    self.server = server
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.mediaTypesRequiringUserActionForPlayback = .all
    view = WKWebView(frame:CGRect(x:0,y:0,width:1024,height:740),configuration:config)
    super.init()
    view.navigationDelegate = self
  }

  private func allows(_ url:URL) -> Bool {
    if server == .movy { return Movy.origin(url) }
    return server == .huraWatch && PushCatalog.origin(url)
  }
  func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction,
               decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
    guard let frame = action.targetFrame, frame.isMainFrame,
          let url = action.request.url, allows(url) else { decisionHandler(.cancel); return }
    decisionHandler(.allow)
  }
  func webView(_ webView:WKWebView, didFailProvisionalNavigation navigation:WKNavigation!, withError error:Error) {
    if (error as NSError).code != NSURLErrorCancelled { failed = .unavailable }
  }
  func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
               decisionHandler:@escaping (WKNavigationResponsePolicy)->Void) {
    if navigationResponse.isForMainFrame {
      do { _ = try Net.validate(navigationResponse.response) }
      catch { failed = Problem.classify(error); decisionHandler(.cancel); return }
    }
    decisionHandler(.allow)
  }
  private func read(_ url:URL,script:String,args:[String:Any]) async throws -> String {
    guard allows(url) else { throw Problem.page }
    try Task.checkCancellation()
    let end = Date().addingTimeInterval(11)
    defer { view.stopLoading(); view.navigationDelegate = nil }
    view.load(URLRequest(url:url,timeoutInterval:10))
    while Date() < end {
      try await Task.sleep(for:.milliseconds(140))
      if let failed { throw failed }
      guard let current = view.url, allows(current) else { continue }
      if let title = view.title, ProviderPage.challenge("<title>"+title+"</title>") { throw Problem.verification }
      let result:Any?
      do { result = try await view.callAsyncJavaScript(script,arguments:args,in:nil,in:.defaultClient) }
      catch {
        try Task.checkCancellation()
        if (error as NSError).code == WKError.Code.javaScriptExceptionOccurred.rawValue { throw Problem.page }
        continue
      }
      if let text = result as? String,
         !text.isEmpty {
        guard let final = view.url, allows(final) else { throw Problem.page }
        if text == "missing" { throw Problem.missing }
        if text == "blocked" { throw Problem.blocked }
        return text
      }
    }
    throw Problem.timeout
  }

  static func push(_ url:URL,query:Bool) async throws -> String {
    let script = #"""
    if(!document.body) return ''
    if(query && !['/browser','/search'].includes(location.pathname)) return ''
    if(!query && location.pathname!==target) return ''
    if(query && !document.querySelector('a[href^="/watch/"],a[href^="https://push2play.st/watch/"]')) {
      if(/showing 0 results/i.test(document.body.innerText)) return 'missing'
      return ''
    }
    if(!query && !document.querySelector('select.wb-ep, h1.title, h2.title')) return ''
    return document.documentElement.outerHTML.slice(0,2000000)
    """#
    return try await ScreenPage(on:.huraWatch).read(url,script:script,args:["query":query,"target":url.path])
  }

  static func search(_ query:String,on server:ViewingServer) async throws -> [Work] {
    if server == .huraWatch { return try await PushCatalog.search(query) }
    guard server == .movy else { throw Problem.missing }
    return try await Deadline.firstValid([true,false]) { direct in
      if !direct { return try await self.suggestions(query,on:server) }
      let names = await TitleLookup.shared.names(query)
      guard let series = names.series, let identity = ScreenIdentity(names.databaseID,series:series),
            let seed = identity.listing(names,on:server), let link = seed.listingURL else { throw Problem.missing }
      try Task.checkCancellation()
      // A shared catalogue ID is a hint only. The site has to confirm its own entry.
      let record = try await self.details(seed,link,on:server)
      return [record.work]
    }
  }

  private static func suggestions(_ query:String,on server:ViewingServer) async throws -> [Work] {
    let name = query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard (2...160).contains(name.count) else { throw Problem.missing }
    let limit = Date().addingTimeInterval(5)
    while slots >= 2 {
      guard Date() < limit else { throw Problem.timeout }
      try await Task.sleep(for:.milliseconds(85))
    }
    try Task.checkCancellation()
    slots += 1
    defer { slots -= 1 }
    let movy = server == .movy
    let content = try await ScreenPage(on:server).read(movy ? Movy.home : Hura.home,
      script:searchScript,args:["name":name,"movy":movy])
    let rows = movy ? Movy.parse(content) : Hura.parse(content)
    guard !rows.isEmpty else { throw Problem.missing }
    return rows
  }

  static func details(_ work:Work,_ url:URL,on server:ViewingServer) async throws -> Record {
    if server == .huraWatch { return try await Hura.details(work,url) }
    let movy = server == .movy
    guard movy ? Movy.valid(url) : Hura.valid(url) else { throw Problem.page }
    let content = try await ScreenPage(on:server).read(url,script:detailsScript,args:[
      "movy":movy,"series":work.series,"season":work.seasonNumber ?? 1,
      "path":url.path, "key":url.lastPathComponent, "query":url.query ?? ""])
    let info = try JSONDecoder().decode(ScreenInfo.self,from:Data(content.utf8))
    let heading = MediaName.key(MediaName(info.title).title)
    guard Visi.titles(work).map(MediaName.key).contains(heading) || MediaName.key(work.showName) == MediaName.key(info.title) else { throw Problem.missing }
    var seed = work
    if seed.poster?.host == "images.metahub.space", let art = ScreenInfo.cover(info.poster,base:url) { seed.poster = art }
    return try info.record(seed,url:url,on:server)
  }

  private static let searchScript = #"""
    if(!document.body) return ''
    const q=s=>document.querySelector(s)
    const input=movy?q('input[placeholder*="search" i],input[aria-label*="Search" i],input[type="search"]'):q('#nav-search-input')
    if(!input){
      if(movy && !window.lookupOpened) {
        const open=q('button[aria-label="Search" i]:not([aria-expanded="true"]),button[title="Search" i]')
        if(open){window.lookupOpened=true;open.click()}
      }
      return ''
    }
    const now=Date.now()
    const ctx=window.lookupState||(window.lookupState={at:0,rows:[],index:0})
    if(!ctx.at || (now-ctx.at>1700 && !ctx.rows.length && !ctx.index && !ctx.retried)){
      if(ctx.at)ctx.retried=true
      ctx.at=now
      input.focus()
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(input,name)
      input.dispatchEvent(new Event('input',{bubbles:true}))
      input.dispatchEvent(new KeyboardEvent('keyup',{key:name.slice(-1),bubbles:true}))
      return ''
    }
    if(!movy){
      const list=q('#nav-search-autocomplete')
      if(list?.querySelector('.autocomplete-item')) return list.innerHTML.slice(0,120000)
      return ''
    }
    const links=[...document.querySelectorAll('a[href]')].filter(a=>/^\/(movie|tv)\/\d+$/.test(a.pathname) && a.closest('[role=dialog], [role=listbox], [data-state=open], [class*=search i]'))
    if(links.length) return JSON.stringify(links.map(a=>{
      let p=a.querySelector('img'),label=p?.alt || a.querySelector('p')?.textContent || a.innerText.split('\n')[0]
      return {href:a.href,name:label.trim(),poster:p?.src||null,year:a.innerText.match(/\b(19|20)\d\d\b/)?.[0]||null}
    }))
    const buttons=[...document.querySelectorAll('button[aria-expanded]')].filter(b=>b.querySelector('p') && b.querySelector('img') && /Movie|Show|TV|Series/i.test(b.innerText))
    if(!buttons.length)return ''
    if(ctx.index>=Math.min(10,buttons.length))return JSON.stringify(ctx.rows)
    const button=buttons[ctx.index]
    const anchor=button.parentElement.querySelector('a[href^="/movie/"],a[href^="/tv/"]')
    if(!anchor || button.getAttribute('aria-expanded')!=='true'){
      if(button.getAttribute('aria-expanded')==='false')button.click()
      if((ctx.attempts=(ctx.attempts||0)+1)>4){ctx.index++;ctx.attempts=0}
      return ''
    }
    ctx.rows.push({name:button.querySelector('p').textContent.trim(),href:anchor.pathname,
      poster:button.querySelector('img').src,year:button.innerText.match(/\b(19|20)\d{2}\b/)?.[0]||null})
    ctx.index++;ctx.attempts=0
    return ''
    """#

  private static let detailsScript = #"""
    if(location.pathname.replace(/\/$/,'')!==path.replace(/\/$/,'') || !document.body)return ''
    if(!movy && new URLSearchParams(location.search).get('id')!==new URLSearchParams(query).get('id'))return ''
    const q=s=>document.querySelector(s), all=s=>[...document.querySelectorAll(s)]
    const text=n=>(n?.textContent||'').trim()
    const title=text(q(movy?'h1,[data-testid="media-title"]':'.detail-title,h1')) ||
      (movy?(q('meta[property="og:title"]')?.content||'').trim().replace(/\s*(?:\||-)\s*Movy.*$/i,''):'')
    if(!title)return ''
    const metadata=all(movy?'span':'.detail-meta span').filter(n=>!n.querySelector('span')).map(text).filter(Boolean).slice(0,12)
    let episodes=[], seasons=[]
    const ctx=window.detailState||(window.detailState={start:Date.now()})
    if(series){
      if(movy){
        const heading=all('h2').find(n=>/^Season \d+$/i.test(text(n)))
        const count=Number(metadata.find(s=>/^\d+ Seasons?$/i.test(s))?.split(' ')[0]||0)
        if(!heading)return ''
        if(text(heading)!=='Season '+season){
          const option=all('[role="option"]').find(x=>text(x)==='Season '+season)
          if(option)option.click()
          else heading.querySelector('button:not([aria-expanded="true"])')?.click()
          return ''
        }
        seasons=Array.from({length:Math.min(count||1,999)},(_,i)=>i+1)
        const prefix='/tv/'+key+'/'+season+'/'
        episodes=all('a[href]').filter(a=>a.pathname.startsWith(prefix)).map(a=>Number(a.pathname.slice(prefix.length))).filter(Number.isInteger)
      }else{
        const list=all('[data-season]')
        if(!list.length){if(!ctx.open){q('#season-btn')?.click();ctx.open=!!q('#season-btn')}return ''}
        ctx.seasons=list.map(n=>Number(n.dataset.season)).filter(Number.isInteger)
        if(!ctx.chosen){
          const choice=list.find(n=>Number(n.dataset.season)===season)
          if(!choice)return 'missing'
          choice.click();ctx.chosen=Date.now()
          return ''
        }
        if(Date.now()-ctx.chosen<350)return ''
        seasons=ctx.seasons
        episodes=all('[data-episode]').map(n=>Number(n.dataset.episode)).filter(Number.isInteger)
        if(!episodes.length&&!ctx.ep){q('#episode-btn')?.click();ctx.ep=!!q('#episode-btn')}
      }
      if(!episodes.length)return ''
    }
    if(!metadata.length && Date.now()-ctx.start<1600)return ''
    return JSON.stringify({title,metadata,episodes,seasons,
      summary:text(q(movy?'h1 + p':'.detail-overview .overview-text,.overview-text,.detail-overview')),
      cast:all(movy?'[aria-label="Actors"] article p:first-of-type':'.cast-name').map(text),
      genres:all(movy?'a[href*="?genres="]':'.genre-tag').map(text).slice(0,8),
      poster:all('img').find(x=>x.alt===title)?.src||null})
    """#
}

#endif
