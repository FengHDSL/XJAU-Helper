/**
 * 农大新闻 API — 解析 news.xjau.edu.cn
 */
import { http } from '@kit.NetworkKit';
import { image } from '@kit.ImageKit';
import { JwApi } from './JwApi';
import { AppState } from '../common/AppState';
import { LogStore } from '../common/LogStore';

export class NewsItem {
  title: string = '';
  url: string = '';
  date: string = '';
  thumb: string = '';
}

export class ContentBlock {
  type: string = 'text'; // 'text' | 'image'
  value: string = '';
}

export class NewsDetail {
  title: string = '';
  date: string = '';
  source: string = '';
  author: string = '';
  views: string = '';
  editor: string = '';
  blocks: ContentBlock[] = [];
}

/** 搜索结果项 */
export class SearchItem {
  title: string = '';
  url: string = '';
  date: string = '';
  category: string = '';
  source: string = '';
  thumb: string = '';
}

export class NewsApi {
  static readonly BASE: string = 'https://news.xjau.edu.cn';
  /** 板块 → 列表页 URL（2026-12 站点改版为 cityMini 新版；键 = NewsPage.tabs 标签短名，全称键已废弃） */
  static readonly SECTION_URLS: Record<string, string> = {
    '要闻': 'https://news.xjau.edu.cn/cityMini/site/ndxw',
    '综合': 'https://news.xjau.edu.cn/cityMini/site/zhxw',
    '科研': 'https://news.xjau.edu.cn/cityMini/site/jxky',
    '媒体': 'https://news.xjau.edu.cn/cityMini/site/mtnd'
  };
  /** 站内搜索页（cityMini 新版：GET query 参数，翻页追加 &pageNo=N；页面为 JS 渲染空壳，真实检索走 SEARCH_API_URL） */
  static readonly SEARCH_URL: string = 'https://news.xjau.edu.cn/cityMini/site/search';
  /** 站内检索 JSON API（站点 news-search.js 的 apiUrl 契约）：/api/site/channels/{channelId}/search，
   *  参数 keywords + searchType(0全部/1标题/2全文) + page(**0 基**，= 页码-1) + pageSize；Spring 分页响应 content[] + totalElements */
  static readonly SEARCH_API_URL: string = 'https://news.xjau.edu.cn/cityMini/site/api/site/channels/6ae43ca48d4a09a7019c706e/search';
  /** 检索每页条数（与站点前端 PAGE_SIZE 一致） */
  static readonly SEARCH_PAGE_SIZE: number = 10;
  /** 已下载的图片（避免重复请求），退出时清空 */
  private static imgCache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();

  /** 抓指定板块列表页（pageIndex 从 1 开始；>1 走栏目路径翻页 /page_N.html——站点 action.js searchStory 契约）→ 列表内嵌缩略图直接返回 */
  static async fetchPage(section: string, pageIndex: number): Promise<NewsItem[]> {
    // 功能浏览模式默认断网；隐藏调试模式（debugNetwork）开启后允许联网
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return [];
    }
    const base: string = NewsApi.SECTION_URLS[section] ?? NewsApi.SECTION_URLS['要闻'];
    let url: string = base;
    if (pageIndex > 1) {
      // cityMini 发布页按栏目路径翻页：/cityMini/site/ndxw → /cityMini/site/ndxw/page_2.html
      url = base + '/page_' + pageIndex + '.html';
    }
    const t0: number = Date.now();
    const resp = await http.createHttp().request(url, { expectDataType: http.HttpDataType.STRING });
    const items: NewsItem[] = NewsApi.parseList(resp.result as string);
    LogStore.logNet('新闻', `列表[${section}]`, `${items.length}条`,
      { url: url, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
    return items;
  }

  /** 去标签 + 实体转空格 + 首尾空白 */
  private static stripTags(s: string): string {
    return s.replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').trim();
  }

  /** 剥离属性值捕获结果首尾成对的包裹引号（39=单引号 / 34=双引号）；
   *  捕获正则一律写成不含引号字符的形式，引号在此统一按字符码处理 */
  private static stripQuotePairs(s: string): string {
    if (s.length >= 2) {
      const first: number = s.charCodeAt(0);
      const last: number = s.charCodeAt(s.length - 1);
      if (first === last && (first === 39 || first === 34)) {
        return s.substring(1, s.length - 1);
      }
    }
    return s;
  }

  private static parseList(html: string): NewsItem[] {
    const items: NewsItem[] = [];
    // cityMini 列表项结构（2026-12 实抓样本）：
    // <li class="news card" ...><a class="con" href="文章URL" title="标题">
    //   <span class="m-pic"><img src="https://rmt.xjau.edu.cn/图床路径"></span>
    //   <span class="m-body"><span class="tit">标题</span><span class="time">yyyy-MM-dd</span></span></a></li>
    // 列表直接内嵌缩略图，无需再抓详情页取图。
    // 正则一律字符串构造且捕获组不含引号字符（引号交给 stripQuotePairs）——规避括号平衡校验误报。
    const liRegex: RegExp = new RegExp('<li class="news[^>]*>[\\s\\S]*?</li>', 'gi');
    let liMatch: RegExpExecArray | null;
    while ((liMatch = liRegex.exec(html)) !== null) {
      const block: string = liMatch[0];
      // src/href 值捕获到空白或标签结束（引号一并捕获 → stripQuotePairs 剥离）；
      // (?:^|\\s) 保证 src= 前是空白/块首，避免误匹配 data-mce-src / data-src 等派生属性
      const hMatch = /(?:^|\s)href=([^\s>]+)/i.exec(block);
      if (hMatch === null) { continue; }
      const tMatch = new RegExp('<span class="tit">([\\s\\S]*?)</span>', 'i').exec(block);
      const dMatch = new RegExp('<span class="time">([\\s\\S]*?)</span>', 'i').exec(block);
      const imMatch = /(?:^|\s)src=([^\s>]+)/i.exec(block);
      const it: NewsItem = new NewsItem();
      it.url = NewsApi.stripQuotePairs(hMatch[1]);
      it.title = tMatch !== null ? NewsApi.stripTags(tMatch[1]) : '';
      it.date = dMatch !== null ? NewsApi.stripTags(dMatch[1]) : '';
      const rawSrc: string = imMatch !== null ? NewsApi.stripQuotePairs(imMatch[1]) : '';
      it.thumb = (rawSrc.startsWith('http') || rawSrc.startsWith('/')) ? rawSrc : '';
      if (it.title.length === 0 || it.url.length === 0) { continue; }
      items.push(it);
    }
    // 结构变更/异常页面 → 通用文章链接兜底解析
    if (items.length === 0) {
      return NewsApi.parseGeneric(html);
    }
    return items;
  }

  /** 通用文章链接兜底解析：适配 cityMini 新版站点（结构未知，按文章 URL 特征抽取标题/链接/日期） */
  private static parseGeneric(html: string): NewsItem[] {
    const items: NewsItem[] = [];
    const seen: Set<string> = new Set<string>();
    // 正则用字符串构造且不含引号字符（href 值连引号一起捕获、下方按字符码剥离，
    // 避免正则字面量里的引号干扰括号平衡校验——项目已知坑）
    const aRegex: RegExp = new RegExp('<a[^>]*href=([^\\s>]+)[^>]*>([\\s\\S]*?)<\\/a>', 'gi');
    let m: RegExpExecArray | null;
    while ((m = aRegex.exec(html)) !== null) {
      const href: string = NewsApi.stripQuotePairs(m[1]);
      // 仅接受文章型链接特征（/art/、article_、detail、.html 等），排除导航/首页/搜索链接
      if (!/(\/art\/|article[_-]|\/detail|\/info\/|\.html?(\?|$))/i.test(href)) { continue; }
      if (/(javascript:|^#|\/search|login|main\.(htm|html)$|index\.(htm|html)$)/i.test(href)) { continue; }
      const abs: string = href.startsWith('http') ? href : NewsApi.BASE + href;
      if (seen.has(abs)) { continue; }
      const text: string = NewsApi.stripTags(m[2]);
      if (text.length < 4 || text.length > 120) { continue; }
      // 日期：锚点结束处向后 300 字符窗口内找 yyyy-mm-dd / yyyy.mm.dd / yyyy/mm/dd
      const tail: string = html.substring(m.index + m[0].length,
        Math.min(m.index + m[0].length + 300, html.length));
      const dm: RegExpMatchArray | null = tail.match(/\d{4}[-/.]\d{1,2}[-/.]\d{1,2}/);
      const it: NewsItem = new NewsItem();
      it.title = text;
      it.url = abs;
      it.date = dm !== null ? dm[0] : '';
      items.push(it);
      seen.add(abs);
    }
    return items;
  }

  static async fetchDetailByUrl(url: string): Promise<NewsDetail> {
    // 功能浏览模式默认断网（详情跟随列表，避免联网）；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return new NewsDetail();
    }
    const t0: number = Date.now();
    const resp = await http.createHttp().request(url, { expectDataType: http.HttpDataType.STRING });
    const d: NewsDetail = NewsApi.parseDetail(resp.result as string);
    LogStore.logNet('新闻', '详情', `${d.blocks.length}块`,
      { url: url, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
    return d;
  }

  /** 下载图片（带防盗链请求头）→ PixelMap，带内存缓存 */
  static async fetchImage(url: string): Promise<image.PixelMap> {
    // 功能浏览模式默认断网；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      throw new Error('offline');
    }
    const cached = NewsApi.imgCache.get(url);
    if (cached !== undefined) {
      return cached;
    }
    const resp = await http.createHttp().request(url, {
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      header: {
        'Referer': NewsApi.BASE + '/',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36',
        'Accept': 'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9'
      }
    });
    const buffer: ArrayBuffer = resp.result as ArrayBuffer;
    const src: image.ImageSource = image.createImageSource(buffer);
    const pm: image.PixelMap = await src.createPixelMap();
    src.release();
    NewsApi.imgCache.set(url, pm);
    return pm;
  }

  /** 是否本站链接（http/https 都算） */
  static isLocalUrl(url: string): boolean {
    return url.startsWith('https://news.xjau.edu.cn') || url.startsWith('http://news.xjau.edu.cn');
  }

  /** 退出应用时清理图片缓存 */
  static clearCache(): void {
    NewsApi.imgCache.clear();
  }

  /** 站内搜索：cityMini 检索 JSON API（news-search.js 契约），page 参数 0 基（= 页码-1），每页 SEARCH_PAGE_SIZE 条 */
  static async search(keyword: string, pageIndex: number): Promise<SearchItem[]> {
    // 功能浏览模式默认断网；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return [];
    }
    const page0: number = Math.max(0, pageIndex - 1);
    const url: string = NewsApi.SEARCH_API_URL +
      '?keywords=' + encodeURIComponent(keyword) +
      '&searchType=0&page=' + page0 + '&pageSize=' + NewsApi.SEARCH_PAGE_SIZE;
    const t0: number = Date.now();
    const resp = await http.createHttp().request(url, {
      header: {
        'Referer': NewsApi.SEARCH_URL,
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36'
      },
      expectDataType: http.HttpDataType.STRING
    });
    const items: SearchItem[] = NewsApi.parseSearchJson(resp.result as string);
    LogStore.logNet('新闻', '搜索', `${items.length}条`,
      { url: url, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
    return items;
  }

  /** 解析检索 API JSON（Spring 分页：content[] + totalElements；
   *  条目字段 title / url / publishTime(ISO) / source / columnName / thumbnails[].url） */
  private static parseSearchJson(jsonText: string): SearchItem[] {
    const items: SearchItem[] = [];
    try {
      const root: Record<string, Object> = JSON.parse(jsonText) as Record<string, Object>;
      const arr: Object[] = (root['content'] ?? []) as Object[];
      for (let i = 0; i < arr.length; i++) {
        const o: Record<string, Object> = arr[i] as Record<string, Object>;
        const it: SearchItem = new SearchItem();
        it.title = typeof o['title'] === 'string' ? o['title'] as string : '';
        it.url = typeof o['url'] === 'string' ? o['url'] as string : '';
        const pt: string = typeof o['publishTime'] === 'string' ? o['publishTime'] as string : '';
        it.date = pt.length >= 10 ? pt.substring(0, 10) : '';
        it.source = typeof o['source'] === 'string' ? o['source'] as string : '';
        it.category = typeof o['columnName'] === 'string' ? o['columnName'] as string : '';
        const thumbs: Object[] = (o['thumbnails'] ?? []) as Object[];
        if (thumbs.length > 0) {
          const t0: Record<string, Object> = thumbs[0] as Record<string, Object>;
          it.thumb = typeof t0['url'] === 'string' ? t0['url'] as string : '';
        }
        if (it.title.length > 0 && it.url.length > 0) {
          items.push(it);
        }
      }
    } catch (e) {
      // JSON 解析失败返回空列表
    }
    return items;
  }

  private static parseDetail(html: string): NewsDetail {
    const d: NewsDetail = new NewsDetail();
    // cityMini 详情页结构（2026-12 实抓样本）：
    //   标题  <h1 class="nd-title">...</h1>
    //   元信息 <div class="nd-time"><span>发布时间：yyyy-MM-dd</span><span>　来源：xx</span><span>　作者：xx</span></div>
    //   正文  <div class="nd-body"><div class="read" id="Content">…<p>/<section>/<img> 混排…</div></div>（footer 前结束）
    // 注意：新版无「浏览次数/编辑/审核人」；且 .read 是正文容器（旧版语义是编辑行，不能按旧逻辑解析）。
    // 正则一律字符串构造且捕获组不含引号字符——规避括号平衡校验误报。
    const tMatch = new RegExp('<h1 class="nd-title">([\\s\\S]*?)</h1>', 'i').exec(html);
    d.title = tMatch !== null ? NewsApi.stripTags(tMatch[1]) : '';
    const mMatch = new RegExp('<div class="nd-time">([\\s\\S]*?)</div>', 'i').exec(html);
    if (mMatch !== null) {
      const meta: string = NewsApi.stripTags(mMatch[1]);
      const dm = /(\d{4}-\d{1,2}-\d{1,2})/.exec(meta);
      d.date = dm !== null ? dm[1] : '';
      const sm = /来源[：:]\s*(\S+)/.exec(meta);
      d.source = sm !== null ? sm[1] : '';
      const am = /作者[：:]\s*(\S+)/.exec(meta);
      d.author = am !== null ? am[1] : '';
    }
    // 正文区：以固定 footer 锚点截尾，避免把页头页脚的 logo/二维码误收进正文
    const bodyMatch = new RegExp('<div class="nd-body">([\\s\\S]*?)<div class="wrapper footer"', 'i').exec(html);
    const bodyHtml: string = bodyMatch !== null ? bodyMatch[1] : '';
    if (bodyHtml.length === 0) {
      return d;
    }
    // 按出现顺序扫 p / section 块（新模板段落两种标签混排），块内先出图、后出剩余文本
    const blockRegex: RegExp = new RegExp('<p[^>]*>[\\s\\S]*?</p>|<section[^>]*>[\\s\\S]*?</section>|<img[^>]*>', 'gi');
    const imgRegex: RegExp = new RegExp('(?:^|\\s)src=([^\\s>]+)', 'gi');
    const imgTagRegex: RegExp = new RegExp('<img[^>]*>', 'gi');
    let bMatch: RegExpExecArray | null;
    while ((bMatch = blockRegex.exec(bodyHtml)) !== null) {
      const block: string = bMatch[0];
      const seenSrc: Set<string> = new Set<string>();
      let imMatch: RegExpExecArray | null;
      imgRegex.lastIndex = 0;
      while ((imMatch = imgRegex.exec(block)) !== null) {
        const src: string = NewsApi.stripQuotePairs(imMatch[1]);
        // 接受绝对地址与本站相对地址（跳过 data: URI），src 与 data-mce-src 同值只取一次
        if (!src.startsWith('http') && !src.startsWith('/')) { continue; }
        const abs: string = src.startsWith('/') ? NewsApi.BASE + src : src;
        if (seenSrc.has(abs)) { continue; }
        seenSrc.add(abs);
        const b: ContentBlock = new ContentBlock();
        b.type = 'image';
        b.value = abs;
        d.blocks.push(b);
      }
      const text: string = NewsApi.stripTags(block.replace(imgTagRegex, ''));
      if (text.length > 0) {
        const tb: ContentBlock = new ContentBlock();
        tb.type = 'text';
        tb.value = text;
        d.blocks.push(tb);
      }
    }
    return d;
  }
}
