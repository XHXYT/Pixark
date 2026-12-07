/**
 * FANBOX WebView 桥：在已加载 fanbox.cc 页面的 WebView 里执行 fetch
 *
 * 背景：post.info 是唯一带正文的端点，但被 Cloudflare 拦非浏览器 TLS
 * （OkHttp/ECH 一律 403 快速失败），只有真 WebView 页面内 fetch 能过 CF。
 * Phase 1 真机实测：页面内 fetch 拿到完整正文（credentials:'include' 自动带 cookie）。
 *
 * 机制：fetch 结果挂 window.__fbp_<tag>，runJavaScript 500ms 轮询取回，
 * 不依赖 javaScriptProxy 注入；调用方负责保证 WebView 当前在 fanbox.cc 页面
 * （onPageEnd 后调用），失败/超时抛错由调用方降级。
 *
 * fanboxWebFetchBinary：正文图床（downloads.fanbox.cc）的二进制取回——
 * ECH 内层 SNI 到 CF 边缘拿不到图、系统栈 DNS 污染超时，WebView 代理通道
 * 是唯一可用链路；字节分块 base64 回传，避开单次脚本回传的字符串长度上限。
 */

import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { createLogger } from '../../common/utils/Logger';
import { normalizeScriptResult } from '../SauceNaoService';

const logger = createLogger('FanboxWebBridge');

/** 页面内 fetch 轮询取回的状态结构 */
interface FanboxFetchStateRaw {
  done?: boolean;
  ok?: boolean;
  text?: string;
  err?: string;
}

/** 全局递增 tag，避免并发 fetch 覆盖同一 window 变量 */
let fetchTagSeq = 0;

/**
 * 在 WebView 当前页面内执行 fetch 并取回响应文本
 * @param controller 已加载 fanbox.cc 页面的 WebView 控制器
 * @param url 目标 URL（api.fanbox.cc/...）
 * @param timeoutMs 总超时（含轮询），默认 30s
 */
export function fanboxPageFetch(
  controller: webview.WebviewController,
  url: string,
  timeoutMs: number = 30000
): Promise<string> {
  return new Promise<string>((resolve, reject) => {
    fetchTagSeq++;
    const tag = fetchTagSeq;
    const varName = `__fbp_${tag}`;
    const script = `(function(){try{` +
      `window.${varName}={done:false,ok:false,text:'',err:''};` +
      `fetch('${url}',{credentials:'include'})` +
      `.then(function(r){return r.text();})` +
      `.then(function(t){window.${varName}.done=true;window.${varName}.ok=true;window.${varName}.text=t;})` +
      `.catch(function(e){window.${varName}.done=true;window.${varName}.err=String(e);});` +
      `return 'started';}catch(e){return 'err:'+e;}})()`;
    let settled = false;
    let polls = 0;
    const maxPolls = Math.max(Math.floor(timeoutMs / 500), 10);
    const finish = (err: Error | null, text: string): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (err !== null) {
        reject(err);
      } else {
        resolve(text);
      }
    };
    try {
      controller.runJavaScript(script, (err: BusinessError, startResult: string) => {
        if (err) {
          finish(new Error(`runJavaScript: ${err.message}`), '');
          return;
        }
        const started = normalizeScriptResult(startResult);
        if (started.startsWith('err:')) {
          finish(new Error(`脚本启动失败: ${started}`), '');
          return;
        }
        const poll = (): void => {
          if (settled) {
            return;
          }
          polls++;
          if (polls > maxPolls) {
            finish(new Error(`${timeoutMs}ms 超时未拿到结果`), '');
            return;
          }
          try {
            controller.runJavaScript(`JSON.stringify(window.${varName}||{done:false})`,
              (pollErr: BusinessError, pollResult: string) => {
                if (settled) {
                  return;
                }
                if (pollErr) {
                  finish(new Error(`轮询失败: ${pollErr.message}`), '');
                  return;
                }
                let state: FanboxFetchStateRaw;
                try {
                  state = JSON.parse(normalizeScriptResult(pollResult)) as FanboxFetchStateRaw;
                } catch (e) {
                  finish(new Error('轮询结果解析失败'), '');
                  return;
                }
                if (state.done === true) {
                  if (state.ok === true) {
                    finish(null, state.text ?? '');
                  } else {
                    finish(new Error(state.err ?? 'fetch failed'), '');
                  }
                  return;
                }
                setTimeout(poll, 500);
              });
          } catch (e) {
            const err = e as BusinessError;
            finish(new Error(`runJavaScript 抛出: ${err.message}`), '');
          }
        };
        setTimeout(poll, 500);
      });
    } catch (e) {
      const err = e as BusinessError;
      finish(new Error(`runJavaScript 抛出: ${err.message}`), '');
    }
    logger.info(`page fetch #${tag} started: ${url}`);
  });
}

/** 二进制分块取回的页面状态 */
interface FanboxBinaryStateRaw {
  done?: boolean;
  ok?: boolean;
  chunks?: number;
  err?: string;
}

let binaryTagSeq = 0;
/** 单块字节数：base64 后约 350KB，runJavaScript 单次回传安全（post.info 231KB 已验证同量级） */
const BINARY_CHUNK_BYTES = 262144;

/**
 * 页面内 fetch 二进制资源（FANBOX 正文图床 downloads.fanbox.cc），
 * 返回原始字节；HTTP 非 2xx / CORS 拦截 / 超时抛错由调用方降级
 */
export function fanboxWebFetchBinary(
  controller: webview.WebviewController,
  url: string,
  timeoutMs: number = 30000
): Promise<ArrayBuffer> {
  return new Promise<ArrayBuffer>((resolve, reject) => {
    binaryTagSeq++;
    const tag = binaryTagSeq;
    const stateVar = `__fbb_${tag}`;
    const dataVar = `__fbb_${tag}_data`;
    const script = `(function(){try{` +
      `window.${stateVar}={done:false,ok:false,chunks:0,err:''};` +
      `window.${dataVar}=[];` +
      `fetch('${url}')` +
      `.then(function(r){if(!r.ok){throw new Error('HTTP '+r.status);}return r.arrayBuffer();})` +
      `.then(function(buf){var b=new Uint8Array(buf);if(b.length===0){throw new Error('empty body');}` +
      `var CH=${BINARY_CHUNK_BYTES};var total=Math.ceil(b.length/CH);var chain=Promise.resolve();` +
      `for(var i=0;i<total;i++){(function(idx){chain=chain.then(function(){` +
      `var blob=new Blob([b.subarray(idx*CH,Math.min((idx+1)*CH,b.length))]);` +
      `return new Promise(function(res,rej){var fr=new FileReader();` +
      `fr.onload=function(){var s=String(fr.result);res(s.substring(s.indexOf(',')+1));};` +
      `fr.onerror=function(){rej(fr.error||new Error('read chunk failed'));};` +
      `fr.readAsDataURL(blob);});}).then(function(b64){window.${dataVar}.push(b64);});})(i);}` +
      `return chain.then(function(){window.${stateVar}.done=true;window.${stateVar}.ok=true;window.${stateVar}.chunks=total;});})` +
      `.catch(function(e){window.${stateVar}.done=true;window.${stateVar}.err=String(e);});` +
      `return 'started';}catch(e){return 'err:'+e;}})()`;
    const empty = new ArrayBuffer(0);
    const deadline = Date.now() + timeoutMs;
    let settled = false;
    let expected = 0;
    let received = 0;
    const chunks: string[] = [];
    const finish = (err: Error | null, buf: ArrayBuffer): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (err !== null) {
        reject(err);
      } else {
        resolve(buf);
      }
    };
    const assemble = (): void => {
      try {
        const helper = new util.Base64Helper();
        const decoded: Uint8Array[] = [];
        let totalLen = 0;
        for (const c of chunks) {
          const d = helper.decodeSync(c);
          decoded.push(d);
          totalLen += d.length;
        }
        const out = new Uint8Array(totalLen);
        let off = 0;
        for (const d of decoded) {
          out.set(d, off);
          off += d.length;
        }
        finish(null, out.buffer);
      } catch (e) {
        finish(new Error(`base64 解码失败: ${e}`), empty);
      }
    };
    const pullChunk = (): void => {
      if (settled) {
        return;
      }
      if (Date.now() > deadline) {
        finish(new Error('分块回传超时'), empty);
        return;
      }
      try {
        controller.runJavaScript(`JSON.stringify(window.${dataVar}.splice(0,1)[0]||'')`,
          (pullErr: BusinessError, pullResult: string) => {
            if (settled) {
              return;
            }
            if (pullErr) {
              finish(new Error(`分块回传失败: ${pullErr.message}`), empty);
              return;
            }
            let b64 = '';
            try {
              b64 = JSON.parse(normalizeScriptResult(pullResult)) as string;
            } catch (e) {
              finish(new Error('分块回传解析失败'), empty);
              return;
            }
            if (b64.length === 0) {
              finish(new Error(`分块不足: ${received}/${expected}`), empty);
              return;
            }
            chunks.push(b64);
            received++;
            if (received >= expected) {
              assemble();
              return;
            }
            setTimeout(pullChunk, 0);
          });
      } catch (e) {
        const err = e as BusinessError;
        finish(new Error(`runJavaScript 抛出: ${err.message}`), empty);
      }
    };
    const poll = (): void => {
      if (settled) {
        return;
      }
      if (Date.now() > deadline) {
        finish(new Error(`${timeoutMs}ms 超时未拿到结果`), empty);
        return;
      }
      try {
        controller.runJavaScript(`JSON.stringify(window.${stateVar}||{done:false})`,
          (pollErr: BusinessError, pollResult: string) => {
            if (settled) {
              return;
            }
            if (pollErr) {
              finish(new Error(`轮询失败: ${pollErr.message}`), empty);
              return;
            }
            let state: FanboxBinaryStateRaw;
            try {
              state = JSON.parse(normalizeScriptResult(pollResult)) as FanboxBinaryStateRaw;
            } catch (e) {
              finish(new Error('轮询结果解析失败'), empty);
              return;
            }
            if (state.done === true) {
              if (state.ok === true) {
                expected = state.chunks ?? 0;
                if (expected <= 0) {
                  finish(new Error('响应无数据块'), empty);
                  return;
                }
                setTimeout(pullChunk, 0);
              } else {
                finish(new Error(state.err ?? 'fetch failed'), empty);
              }
              return;
            }
            setTimeout(poll, 500);
          });
      } catch (e) {
        const err = e as BusinessError;
        finish(new Error(`runJavaScript 抛出: ${err.message}`), empty);
      }
    };
    try {
      controller.runJavaScript(script, (err: BusinessError, startResult: string) => {
        if (err) {
          finish(new Error(`runJavaScript: ${err.message}`), empty);
          return;
        }
        const started = normalizeScriptResult(startResult);
        if (started.startsWith('err:')) {
          finish(new Error(`脚本启动失败: ${started}`), empty);
          return;
        }
        setTimeout(poll, 500);
      });
    } catch (e) {
      const err = e as BusinessError;
      finish(new Error(`runJavaScript 抛出: ${err.message}`), empty);
    }
    logger.info(`binary fetch #${tag} started: ${url}`);
  });
}
