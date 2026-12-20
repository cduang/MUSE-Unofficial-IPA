import Foundation

/// Muse 的名字和头像，从 muse.ai 页面同步。
/// 来源按优先级：页面接口返回的 JSON（fetch/WebSocket 钩子扫描）、
/// 页面 DOM 里的头像图和相邻文字、本地缓存。
struct MuseIdentity: Codable, Equatable {
    var name: String?
    var avatarURL: String?
    var email: String?
    var status: String?

    enum CodingKeys: String, CodingKey {
        case name
        case avatarURL = "avatarUrl"
        case email
        case status
    }
}

enum IdentityScript {
    /// 文档开始注入：钩住 fetch 和 WebSocket 的 JSON，
    /// 扫描里面像 Muse 身份的对象，存到 window.__museIdentity
    /// 和 localStorage。只读，不改页面数据。
    static let source = #"""
    (() => {
      try {
        if (window.__museIdentityInstalled) return;
        window.__museIdentityInstalled = true;
        const KEY = '__muse_identity_v1__';
        try {
          const cached = localStorage.getItem(KEY);
          if (cached) window.__museIdentity = JSON.parse(cached);
        } catch (_) {}

        const badNames = ['空闲中','在线','忙碌','离线','工作中','思考中','Idle','Online','Busy','Offline'];
        const nameKeys = ['assistantName','assistant_name','agentName','agent_name','museName','muse_name','companionName','displayName','display_name','name'];
        const avatarKeys = ['avatarUrl','avatar_url','avatar','profileImageUrl','profile_image_url','imageUrl','image_url','photoUrl','photo_url','picture'];
        const looksLikeImage = (v) => typeof v === 'string' && /^https?:\/\//.test(v) &&
          (/(\.png|\.jpe?g|\.webp|\.gif)(\?|$)/i.test(v) || /avatar|profile|photo|image/i.test(v));

        const save = (name, avatar, email) => {
          if (!name && !avatar && !email) return;
          const current = window.__museIdentity || {};
          const next = {
            name: name || current.name || null,
            avatarUrl: avatar || current.avatarUrl || null,
            email: email || current.email || null
          };
          if (next.name === current.name && next.avatarUrl === current.avatarUrl && next.email === current.email) return;
          window.__museIdentity = next;
          try { localStorage.setItem(KEY, JSON.stringify(next)); } catch (_) {}
        };

        const scan = (node, depth, contextHint) => {
          if (!node || typeof node !== 'object' || depth > 6) return;
          if (Array.isArray(node)) {
            for (const item of node.slice(0, 40)) scan(item, depth + 1, contextHint);
            return;
          }
          let name = null, avatar = null;
          for (const k of nameKeys) {
            if (typeof node[k] === 'string' && node[k].trim() && node[k].length <= 40) { name = node[k].trim(); break; }
          }
          for (const k of avatarKeys) {
            if (looksLikeImage(node[k])) { avatar = node[k]; break; }
          }
          // 名字和头像同时出现、且上下文像助手身份时才采信，
          // 避免把用户自己的名字头像当成 Muse 的。
          const hint = contextHint || '';
          const agentHint = /assistant|agent|muse|companion|bot/i.test(hint);
          const userHint = /user|account|profile|owner|member/i.test(hint);
          const email = (typeof node.email === 'string' && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(node.email)) ? node.email : null;
          if (email) save(null, null, email);
          const explicitName = ['assistantName','assistant_name','agentName','agent_name','museName','muse_name','companionName']
            .some((k) => typeof node[k] === 'string' && node[k].trim());
          const explicitAvatar = typeof node.avatarUrl === 'string' || typeof node.avatar_url === 'string';
          if (!userHint && name && avatar && (agentHint || explicitName || explicitAvatar)) save(name, avatar, null);
          else if (!userHint && avatar && (agentHint || explicitAvatar)) save(null, avatar, null);
          else if (!userHint && name && (agentHint || explicitName)) save(name, null, null);

          for (const [k, v] of Object.entries(node)) {
            if (v && typeof v === 'object') scan(v, depth + 1, k);
          }
        };

        const inspectText = (text) => {
          const cur = window.__museIdentity || {};
          if (cur.name && cur.avatarUrl && cur.email) return;
          if (!text || text.length > 600000) return;
          if (!/avatar|displayName|assistantName|agentName|museName|email/i.test(text)) return;
          try { scan(JSON.parse(text), 0, ''); } catch (_) {
            for (const line of text.split('\n').slice(0, 60)) {
              const trimmed = line.replace(/^data:\s*/, '').trim();
              if (trimmed.startsWith('{')) {
                try { scan(JSON.parse(trimmed), 0, ''); } catch (_) {}
              }
            }
          }
        };

        if (typeof window.fetch === 'function') {
          const origFetch = window.fetch.bind(window);
          window.fetch = function(input, init) {
            const p = origFetch(input, init);
            try {
              const rawURL = typeof input === 'string' ? input : (input && input.url) || '';
              try {
                const u = new URL(rawURL, location.origin);
                window.__museApiLog = window.__museApiLog || [];
                if (!window.__museApiLog.includes(u.pathname)) {
                  window.__museApiLog.push(u.pathname);
                  if (window.__museApiLog.length > 80) window.__museApiLog.shift();
                }
              } catch (_) {}
              p.then((resp) => {
                try {
                  const ct = (resp.headers && resp.headers.get ? (resp.headers.get('content-type') || '') : '').toLowerCase();
                  const len = parseInt(resp.headers.get('content-length') || '0', 10);
                  if (ct.includes('json') && resp.clone && (!len || len < 600000)) {
                    resp.clone().text().then(inspectText).catch(() => {});
                  }
                } catch (_) {}
              }).catch(() => {});
            } catch (_) {}
            return p;
          };
        }

        const OrigWS = window.WebSocket;
        if (OrigWS) {
          window.WebSocket = function(url, protocols) {
            const ws = protocols ? new OrigWS(url, protocols) : new OrigWS(url);
            try {
              ws.addEventListener('message', (event) => {
                if (typeof event.data === 'string') inspectText(event.data);
              });
            } catch (_) {}
            return ws;
          };
          window.WebSocket.prototype = OrigWS.prototype;
          Object.assign(window.WebSocket, OrigWS);
        }
      } catch (_) {}
    })();
    """#

    /// DOM 兜底扫描：找头像图和它附近的名字文字。
    static let domScan = #"""
    (() => {
      try {
        let result = window.__museIdentity || {};
        if (!result.email) {
          const match = (document.body && document.body.innerText || '').match(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/);
          if (match) result.email = match[0];
        }
        if (badNames.includes(result.name)) result.name = null;
        if (!result.email) {
          try {
            const emailRe = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/;
            const pools = [document.cookie || '', document.body ? document.body.innerText.slice(0, 20000) : ''];
            for (const store of [localStorage, sessionStorage]) {
              for (let i = 0; i < store.length; i++) {
                const v = store.getItem(store.key(i)) || '';
                if (v.length < 200000) pools.push(v);
              }
            }
            for (const pool of pools) {
              const m = pool.match(emailRe);
              if (m) { result.email = m[0]; break; }
            }
          } catch (e) {}
        }
        if (result.name && result.avatarUrl && result.email) return JSON.stringify(result);

        if (!result.avatarUrl || !result.name) {
          const texts = [];
          document.querySelectorAll('script').forEach((el) => {
            const t = el.textContent || '';
            if (t.length < 2000000 && /avatar|assistantName|displayName/i.test(t)) texts.push(t);
          });
          try {
            for (let i = 0; i < localStorage.length; i++) {
              const v = localStorage.getItem(localStorage.key(i)) || '';
              if (v.length < 500000 && /avatar/i.test(v)) texts.push(v);
            }
          } catch (_) {}
          for (const t of texts) {
            if (!result.avatarUrl) {
              const m = t.match(/"avatar_?[Uu]rl"\s*:\s*"(https?:[^"]+)"/);
              if (m) result.avatarUrl = m[1].replace(/\\\//g, '/');
            }
            if (!result.name) {
              const m = t.match(/"(?:assistantName|agentName|museName|companionName)"\s*:\s*"([^"]{1,40})"/);
              if (m) result.name = m[1];
            }
            if (result.avatarUrl && result.name) break;
          }
        }

        const imgs = Array.from(document.querySelectorAll('img'));
        for (const img of imgs) {
          const src = img.currentSrc || img.src || '';
          const alt = (img.alt || '').toLowerCase();
          const r = img.getBoundingClientRect();
          if (!src.startsWith('http')) continue;
          if (r.width < 20 || r.width > 160 || Math.abs(r.width - r.height) > 8) continue;
          const hint = alt + ' ' + (img.className || '');
          if (!/avatar|muse|assistant|profile/.test(hint) && r.top > 220) continue;
          if (!result.avatarUrl) result.avatarUrl = src;
          if (!result.name) {
            let node = img;
            for (let i = 0; i < 4 && node; i++) {
              node = node.parentElement;
              if (!node) break;
              const texts = Array.from(node.querySelectorAll('span,div,p'))
                .map((el) => (el.innerText || '').trim())
                .filter((t) => t && t.length <= 30 && !/muse\.ai|feed|ideas|goals|library|chat/i.test(t));
              if (texts.length > 0) { result.name = texts[0]; break; }
            }
          }
          if (result.name && result.avatarUrl) break;
        }
        if (result.name || result.avatarUrl) {
          window.__museIdentity = result;
          try { localStorage.setItem('__muse_identity_v1__', JSON.stringify(result)); } catch (_) {}
        }
        return JSON.stringify(result);
      } catch (_) { return JSON.stringify({}); }
    })()
    """#
}
