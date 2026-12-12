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
  /** 站内搜索页（cityMini 新版：GET query 参数，翻页追加 &page=N） */
  static readonly SEARCH_URL: string = 'https://news.xjau.edu.cn/cityMini/site/search';
  /** 已下载的图片（避免重复请求），退出时清空 */
  private static imgCache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();

  /** 抓指定板块列表页（pageIndex 从 1 开始，>1 追加 ?page=N 分页参数）→ 并行抓每篇详情取第一张图做缩略图 */
  static async fetchPage(section: string, pageIndex: number): Promise<NewsItem[]> {
    // 功能浏览模式默认断网；隐藏调试模式（debugNetwork）开启后允许联网
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return [];
    }
    const base: string = NewsApi.SECTION_URLS[section] ?? NewsApi.SECTION_URLS['要闻'];
    let url: string = base;
    if (pageIndex > 1) {
      // cityMini 列表分页：?page=N（旧版 listN.htm 结构已随站点改版废弃）
      url = base + '?page=' + pageIndex;
    }
    const t0: number = Date.now();
    const resp = await http.createHttp().request(url, { expectDataType: http.HttpDataType.STRING });
    const items: NewsItem[] = NewsApi.parseList(resp.result as string);
    LogStore.logNet('新闻', `列表[${section}]`, `${items.length}条`,
      { url: url, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
    const jobs: Promise<void>[] = [];
    for (let i = 0; i < items.length; i++) {
      jobs.push(NewsApi.fillThumb(items[i]));
    }
    await Promise.all(jobs);
    return items;
  }

  private static async fillThumb(item: NewsItem): Promise<void> {
    // 外链（非本站）不抓缩略图/详情（媒体农大等外部转载）
    if (!item.url.startsWith(NewsApi.BASE)) { return; }
    try {
      const d: NewsDetail = await NewsApi.fetchDetailByUrl(item.url);
      for (const b of d.blocks) {
        if (b.type === 'image') { item.thumb = b.value; return; }
      }
    } catch (e) {
      // 单篇失败不影响列表
    }
  }

  private static parseList(html: string): NewsItem[] {
    const items: NewsItem[] = [];
    const itemRegex = /<a[^>]*class="[^"]*column-news-item[^"]*"[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/gi;
    let itMatch: RegExpExecArray | null;
    while ((itMatch = itemRegex.exec(html)) !== null) {
      const href: string = itMatch[1];
      const body: string = itMatch[2];
      const tMatch = /<span[^>]*class="[^"]*column-news-title[^"]*"[^>]*>([\s\S]*?)<\/span>/i.exec(body);
      const dMatch = /<span[^>]*class="[^"]*column-news-date[^"]*"[^>]*>([\s\S]*?)<\/span>/i.exec(body);
      // 媒体农大等板块的 href 可能是完整绝对 URL，不能盲目拼接 BASE
      const url: string = href.startsWith('http') ? href : NewsApi.BASE + href;
      items.push({
        title: tMatch !== null ? tMatch[1].replace(/<[^>]+>/g, '').trim() : '',
        url: url,
        date: dMatch !== null ? dMatch[1].replace(/<[^>]+>/g, '').trim() : '',
        thumb: ''
      });
    }
    // cityMini 新版列表页未命中旧版 column-news-item 结构 → 通用文章链接兜底解析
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
      let href: string = m[1];
      // href 捕获含包裹引号（39=单引号 / 34=双引号）：首尾成对时剥离
      if (href.length >= 2) {
        const first: number = href.charCodeAt(0);
        const last: number = href.charCodeAt(href.length - 1);
        if (first === last && (first === 39 || first === 34)) {
          href = href.substring(1, href.length - 1);
        }
      }
      // 仅接受文章型链接特征（/art/、article_、detail、.html 等），排除导航/首页/搜索链接
      if (!/(\/art\/|article[_-]|\/detail|\/info\/|\.html?(\?|$))/i.test(href)) { continue; }
      if (/(javascript:|^#|\/search|login|main\.(htm|html)$|index\.(htm|html)$)/i.test(href)) { continue; }
      const abs: string = href.startsWith('http') ? href : NewsApi.BASE + href;
      if (seen.has(abs)) { continue; }
      const text: string = m[2].replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').trim();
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

  /** 站内搜索：GET cityMini 搜索页（query 参数，翻页追加 &page=N），解析结果 HTML */
  static async search(keyword: string, pageIndex: number): Promise<SearchItem[]> {
    // 功能浏览模式默认断网；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return [];
    }
    let url: string = NewsApi.SEARCH_URL + '?query=' + encodeURIComponent(keyword);
    if (pageIndex > 1) {
      url += '&page=' + pageIndex;
    }
    const t0: number = Date.now();
    const resp = await http.createHttp().request(url, {
      header: {
        'Referer': NewsApi.BASE + '/',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36'
      },
      expectDataType: http.HttpDataType.STRING
    });
    const items: SearchItem[] = NewsApi.parseSearch(resp.result as string);
    LogStore.logNet('新闻', '搜索', `${items.length}条`,
      { url: url, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
    return items;
  }

  /** 解析搜索结果 data HTML → SearchItem[] */
  private static parseSearch(html: string): SearchItem[] {
    const items: SearchItem[] = [];
    const itemRegex = /<div class="result_item[\s\S]*?(?=<div class="result_item|$)/gi;
    let itMatch: RegExpExecArray | null;
    while ((itMatch = itemRegex.exec(html)) !== null) {
      const block: string = itMatch[0];
      const aMatch = /<a href='([^']*)'[^>]*>([\s\S]*?)<\/a>/i.exec(block);
      if (aMatch === null) { continue; }
      const item: SearchItem = new SearchItem();
      item.url = aMatch[1];
      item.title = aMatch[2].replace(/<[^>]+>/g, '').trim();
      const dm = /发布时间:([\d-]+)/.exec(block);
      item.date = dm !== null ? dm[1] : '';
      const cm = /目录:([^<]*(?:<[^>]+>[^<]*)*)<\/span>/i.exec(block);
      item.category = cm !== null ? cm[1].replace(/<[^>]+>/g, '').trim() : '';
      const sm = /出处:([^<]*(?:<[^>]+>[^<]*)*)<\/span>/i.exec(block);
      item.source = sm !== null ? sm[1].replace(/<[^>]+>/g, '').trim() : '';
      const im = /<img[^>]*class="item_image"[^>]*src="([^"]*)"/i.exec(block);
      if (im !== null) {
        let src: string = im[1];
        if (src.startsWith('/')) { src = NewsApi.BASE + src; }
        item.thumb = src;
      }
      items.push(item);
    }
    // cityMini 新版搜索页未命中旧版 result_item 结构 → 通用文章链接兜底（分类/出处留空）
    if (items.length === 0) {
      const generic: NewsItem[] = NewsApi.parseGeneric(html);
      for (let i = 0; i < generic.length; i++) {
        const s: SearchItem = new SearchItem();
        s.title = generic[i].title;
        s.url = generic[i].url;
        s.date = generic[i].date;
        items.push(s);
      }
    }
    return items;
  }

  private static parseDetail(html: string): NewsDetail {
    const d: NewsDetail = new NewsDetail();
    // 标题（双引号或单引号都兼容）
    const tMatch = /<h1[^>]*class=['"][^'"]*arti-title[^'"]*['"][^>]*>([\s\S]*?)<\/h1>/i.exec(html);
    d.title = tMatch !== null ? tMatch[1].replace(/<[^>]+>/g, '').trim() : '';
    // 元信息
    const mMatch = /<p[^>]*class=['"][^'"]*arti-metas[^'"]*['"][^>]*>([\s\S]*?)<\/p>/i.exec(html);
    if (mMatch !== null) {
      const meta: string = mMatch[1];
      const dm = /发布时间[：:]\s*(\d{4}-\d{2}-\d{2})/.exec(meta);
      d.date = dm !== null ? dm[1] : '';
      const sm = /来源[：:]\s*(.+?)(?:<\/span>|$)/i.exec(meta);
      d.source = sm !== null ? sm[1].replace(/<[^>]+>/g, '').trim() : '';
      const am = /作者[：:]\s*(.+?)(?:摄影|<\/span>|$)/i.exec(meta);
      d.author = am !== null ? am[1].replace(/<[^>]+>/g, '').trim() : '';
      // 浏览量：浏览次数:<span class="WP_VisitCount">1513</span>
      const vm = /浏览次数[：:]\s*(?:<[^>]+>)*\s*([\d,]+)/i.exec(meta);
      d.views = vm !== null ? vm[1].trim() : '';
    }
    // 编辑 / 审核人：<div class="read" style="float:right">编辑:xxx 审核人:yyy</div>
    const readRegex = /<div[^>]*class="[^"]*read[^"]*"[^>]*>([\s\S]*?)<\/div>/gi;
    let readMatch: RegExpExecArray | null;
    while ((readMatch = readRegex.exec(html)) !== null) {
      const txt: string = readMatch[1].replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').trim();
      if (txt.indexOf('编辑') >= 0 || txt.indexOf('审核') >= 0) {
        d.editor = txt;
        break;
      }
    }
    // 正文区：wp_articlecontent（注意该站用单引号 class！）
    const bodyMatch = /<div[^>]*class=['"][^'"]*wp_articlecontent[^'"]*['"][^>]*>([\s\S]*?)<\/div>/i.exec(html);
    const bodyHtml: string = bodyMatch !== null ? bodyMatch[1] : '';
    // 按 <p> 顺序解析
    const pRegex = /<p[^>]*>([\s\S]*?)<\/p>/gi;
    let pMatch: RegExpExecArray | null;
    while ((pMatch = pRegex.exec(bodyHtml)) !== null) {
      const inner: string = pMatch[1];
      const imgRegex = /<img[^>]*src=['"]([^'"]*)['"][^>]*>/gi;
      let hasImg = false;
      let imgMatch: RegExpExecArray | null;
      while ((imgMatch = imgRegex.exec(inner)) !== null) {
        hasImg = true;
        let src: string = imgMatch[1];
        if (src.startsWith('/')) { src = NewsApi.BASE + src; }
        const block: ContentBlock = new ContentBlock();
        block.type = 'image';
        block.value = src;
        d.blocks.push(block);
      }
      if (!hasImg) {
        const text: string = inner.replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').trim();
        if (text.length > 0) {
          const block: ContentBlock = new ContentBlock();
          block.type = 'text';
          block.value = text;
          d.blocks.push(block);
        }
      }
    }
    return d;
  }
}
