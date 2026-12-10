import Foundation

/// 说明：macOS WKWebView 同源注入脚本集合（网页模态框 + 侧栏「本机 Codex」卡片）。
/// 作用：复用与 Windows 版完全一致的 8889 视觉风格（去掉 macOS 不需要的 WSL 项），通过 webkit messageHandlers 与宿主通信。
enum GatewayWebScripts {
    /// 说明：现代白底圆角网页模态框脚本（密码补输窗 + 配置/检测/清理结果报告窗）。
    /// 作用：复用 8889 网页已有模态框类名并附带兜底样式，替代原生系统弹窗。
    static let modalScript: String = #"""
(() => {
  if (window.__gwDesktopModals || window.top !== window.self) return;
  if (window.location.protocol !== 'http:' && window.location.protocol !== 'https:') return;

  const MODAL_STYLE_ID = 'gw-desktop-modal-style';
  const MODAL_STYLE_TEXT = `
.gw-modal-backdrop { position: fixed; inset: 0; z-index: 10050; background: rgba(15, 23, 42, 0.36); backdrop-filter: blur(2px); display: flex; align-items: center; justify-content: center; padding: 20px; box-sizing: border-box; font-family: var(--font-sans, "PingFang SC", -apple-system, BlinkMacSystemFont, sans-serif); }
.gw-modal-backdrop * { box-sizing: border-box; }
.gw-modal-dialog { width: 100%; max-width: 460px; background: #ffffff; border: 1px solid #e2e8f0; border-radius: 16px; padding: 20px 22px 18px; box-shadow: 0 20px 44px rgba(15, 23, 42, 0.18); display: flex; flex-direction: column; gap: 14px; color: var(--color-text-primary, #18232d); }
.gw-modal-dialog.is-report { max-width: 580px; }
.gw-modal-header { display: flex; align-items: center; justify-content: space-between; gap: 12px; }
.gw-modal-title-wrap { display: flex; align-items: center; gap: 8px; min-width: 0; }
.gw-modal-title { margin: 0; font-size: 16px; font-weight: 600; line-height: 1.4; color: var(--color-text-primary, #18232d); }
.gw-modal-badge { display: inline-flex; align-items: center; height: 22px; padding: 0 9px; border-radius: 999px; font-size: 11px; font-weight: 600; flex-shrink: 0; }
.gw-modal-badge.is-ok { background: #ecfdf5; color: #047857; }
.gw-modal-badge.is-err { background: #fef2f2; color: #b91c1c; }
.gw-modal-close { width: 28px; height: 28px; padding: 0; border: none; border-radius: 8px; background: transparent; color: var(--color-text-secondary, #4b5865); font-size: 18px; line-height: 1; cursor: pointer; display: inline-flex; align-items: center; justify-content: center; transition: background-color 0.15s ease, color 0.15s ease; flex-shrink: 0; }
.gw-modal-close:hover { background: #f1f5f9; color: var(--color-text-primary, #18232d); }
.gw-modal-subtitle { margin: -4px 0 0; font-size: 13px; line-height: 1.6; color: var(--color-text-secondary, #4b5865); }
.gw-modal-form { display: flex; flex-direction: column; gap: 12px; margin: 0; }
.gw-modal-field { display: flex; flex-direction: column; gap: 6px; }
.gw-modal-label { font-size: 13px; font-weight: 500; color: var(--color-text-primary, #18232d); }
.gw-modal-input { width: 100%; height: 38px; padding: 0 12px; border: 1px solid var(--color-border-default, #d0d7e2); border-radius: 8px; background: #ffffff; color: var(--color-text-primary, #18232d); font-family: inherit; font-size: 14px; outline: none; transition: border-color 0.15s ease, box-shadow 0.15s ease; }
.gw-modal-input:focus { border-color: var(--color-primary, #2563eb); box-shadow: 0 0 0 3px rgba(37, 99, 235, 0.14); }
.gw-modal-error { padding: 8px 12px; border-radius: 8px; border: 1px solid #fecaca; background: #fef2f2; color: #b91c1c; font-size: 13px; line-height: 1.5; }
.gw-report-pre { margin: 0; padding: 12px 14px; max-height: 55vh; overflow: auto; border-radius: 10px; border: 1px solid #e2e8f0; background: #f8fafc; color: var(--color-text-primary, #18232d); font-family: "SF Mono", Menlo, Monaco, var(--font-sans, "PingFang SC", sans-serif); font-size: 12.5px; line-height: 1.65; white-space: pre-wrap; word-break: break-word; user-select: text; -webkit-user-select: text; }
.gw-modal-actions { display: flex; align-items: center; justify-content: flex-end; gap: 8px; margin-top: 2px; }
.gw-modal-btn-secondary { height: 36px; padding: 0 16px; border-radius: 8px; border: 1px solid var(--color-border-default, #d0d7e2); background: #ffffff; color: var(--color-text-secondary, #4b5865); font-family: inherit; font-size: 13px; font-weight: 500; cursor: pointer; transition: background-color 0.15s ease, border-color 0.15s ease, color 0.15s ease; }
.gw-modal-btn-secondary:hover { background: #f8fafc; border-color: #b7c4d6; color: var(--color-text-primary, #18232d); }
.gw-modal-btn-primary { height: 36px; padding: 0 18px; border: none; border-radius: 8px; background: var(--color-primary, #2563eb); color: #ffffff; font-family: inherit; font-size: 13px; font-weight: 600; cursor: pointer; transition: background-color 0.15s ease; }
.gw-modal-btn-primary:hover { background: var(--color-primary-hover, #1d4ed8); }
`;

  let activeBackdrop = null;
  let activeCleanup = null;

  const ensureModalStyle = () => {
    const host = document.head || document.documentElement;
    if (!host || document.getElementById(MODAL_STYLE_ID)) return;
    const style = document.createElement('style');
    style.id = MODAL_STYLE_ID;
    style.textContent = MODAL_STYLE_TEXT;
    host.appendChild(style);
  };
  const closeActive = () => {
    if (activeCleanup) { const fn = activeCleanup; activeCleanup = null; fn(); }
    if (activeBackdrop && activeBackdrop.parentNode) activeBackdrop.remove();
    activeBackdrop = null;
  };
  const el = (tag, cls, text) => {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text) node.textContent = text;
    return node;
  };
  const mountModal = (dialog, onDismiss) => {
    ensureModalStyle();
    closeActive();
    if (!document.body) return false;
    const backdrop = el('div', 'confirm-modal-backdrop gw-modal-backdrop');
    backdrop.appendChild(dialog);
    const onKeyDown = (event) => {
      if (event.key === 'Escape') { event.preventDefault(); closeActive(); if (onDismiss) onDismiss(); }
    };
    backdrop.addEventListener('click', (event) => {
      if (event.target === backdrop) { closeActive(); if (onDismiss) onDismiss(); }
    });
    document.addEventListener('keydown', onKeyDown, true);
    activeCleanup = () => document.removeEventListener('keydown', onKeyDown, true);
    activeBackdrop = backdrop;
    document.body.appendChild(backdrop);
    return true;
  };
  const copyText = (text, btn) => {
    const markCopied = () => {
      const prev = btn.textContent;
      btn.textContent = '已复制';
      setTimeout(() => { if (btn.isConnected) btn.textContent = prev; }, 1500);
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(markCopied).catch(() => {});
      return;
    }
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    try { if (document.execCommand('copy')) markCopied(); } catch (_) {}
    ta.remove();
  };

  const openPassword = (initialUser, onSubmit, onCancel) => {
    const dialog = el('div', 'confirm-modal-dialog add-account-modal-dialog gw-modal-dialog');
    dialog.setAttribute('role', 'dialog');
    dialog.setAttribute('aria-modal', 'true');
    dialog.setAttribute('aria-label', '输入网关登录密码');

    const header = el('div', 'add-account-modal-header gw-modal-header');
    header.appendChild(el('h2', 'confirm-modal-title gw-modal-title', '输入网关登录密码'));
    const closeBtn = el('button', 'gw-modal-close', '×');
    closeBtn.type = 'button';
    closeBtn.setAttribute('aria-label', '关闭');
    header.appendChild(closeBtn);

    const sub = el('p', 'gw-modal-subtitle', '已检测到网关登录态，本次重启未缓存密码。请输入登录密码以写入本机代理配置（仅保存在当前运行内存中，不写入设置文件）。');
    const form = el('form', 'gw-modal-form');

    const userField = el('div', 'add-account-field gw-modal-field');
    userField.appendChild(el('label', 'add-account-label gw-modal-label', '用户名'));
    const userInput = el('input', 'add-account-input gw-modal-input');
    userInput.type = 'text';
    userInput.value = initialUser || '';
    userInput.placeholder = '请输入网关用户名';
    userInput.autocomplete = 'username';
    userField.appendChild(userInput);

    const passField = el('div', 'add-account-field gw-modal-field');
    passField.appendChild(el('label', 'add-account-label gw-modal-label', '登录密码'));
    const passInput = el('input', 'add-account-input gw-modal-input');
    passInput.type = 'password';
    passInput.placeholder = '请输入登录密码';
    passInput.autocomplete = 'current-password';
    passField.appendChild(passInput);

    const errBox = el('div', 'add-account-error-box gw-modal-error');
    errBox.setAttribute('role', 'alert');
    errBox.style.display = 'none';

    const actions = el('div', 'confirm-modal-actions gw-modal-actions');
    const cancelBtn = el('button', 'confirm-modal-btn-cancel gw-modal-btn-secondary', '取消');
    cancelBtn.type = 'button';
    const okBtn = el('button', 'add-account-btn-primary gw-modal-btn-primary', '确定并配置');
    okBtn.type = 'submit';
    actions.append(cancelBtn, okBtn);

    form.append(userField, passField, errBox, actions);
    dialog.append(header, sub, form);

    const dismiss = () => { passInput.value = ''; if (onCancel) onCancel(); };
    closeBtn.addEventListener('click', () => { closeActive(); dismiss(); });
    cancelBtn.addEventListener('click', () => { closeActive(); dismiss(); });
    const clearErr = () => { errBox.style.display = 'none'; errBox.textContent = ''; };
    userInput.addEventListener('input', clearErr);
    passInput.addEventListener('input', clearErr);
    form.addEventListener('submit', (event) => {
      event.preventDefault();
      const user = (userInput.value || '').trim();
      const pass = passInput.value || '';
      if (!user) { errBox.textContent = '请输入网关用户名'; errBox.style.display = 'block'; userInput.focus(); return; }
      if (!pass) { errBox.textContent = '请输入网关登录密码'; errBox.style.display = 'block'; passInput.focus(); return; }
      passInput.value = '';
      closeActive();
      if (onSubmit) onSubmit(user, pass);
    });

    if (mountModal(dialog, dismiss)) {
      (userInput.value ? passInput : userInput).focus();
    }
  };

  const openReport = (title, report, ok) => {
    const dialog = el('div', 'confirm-modal-dialog gw-modal-dialog is-report');
    dialog.setAttribute('role', 'dialog');
    dialog.setAttribute('aria-modal', 'true');
    dialog.setAttribute('aria-label', title || 'AI 网关');

    const header = el('div', 'add-account-modal-header gw-modal-header');
    const titleWrap = el('div', 'gw-modal-title-wrap');
    titleWrap.append(
      el('h2', 'confirm-modal-title gw-modal-title', title || 'AI 网关'),
      el('span', 'gw-modal-badge ' + (ok ? 'is-ok' : 'is-err'), ok ? '完成' : '提示')
    );
    const closeBtn = el('button', 'gw-modal-close', '×');
    closeBtn.type = 'button';
    closeBtn.setAttribute('aria-label', '关闭');
    header.append(titleWrap, closeBtn);

    const pre = el('pre', 'gw-report-pre', report || '');
    const actions = el('div', 'confirm-modal-actions gw-modal-actions');
    const copyBtn = el('button', 'confirm-modal-btn-cancel gw-modal-btn-secondary', '复制结果');
    copyBtn.type = 'button';
    const okBtn = el('button', 'add-account-btn-primary gw-modal-btn-primary', '确定');
    okBtn.type = 'button';
    actions.append(copyBtn, okBtn);

    dialog.append(header, pre, actions);
    closeBtn.addEventListener('click', closeActive);
    okBtn.addEventListener('click', closeActive);
    copyBtn.addEventListener('click', () => copyText(report || '', copyBtn));

    if (mountModal(dialog, null)) {
      okBtn.focus();
    }
  };

  window.__gwDesktopModals = { openPassword, openReport, close: closeActive };
})();
"""#

    /// 说明：侧栏左下角「本机 Codex」卡片挂载与同源认证 fetch 桥接脚本。
    /// 作用：监听登录/退出/切号、渲染与 .sidebar-user-card 同款圆角卡片并转发点击动作给 Swift 宿主。
    static let bridgeScript: String = #"""
(() => {
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.gwDesktop;
  if (window.__gwDesktopBridgeInstalled || !handler) return;
  window.__gwDesktopBridgeInstalled = true;

  const origFetch = window.fetch.bind(window);
  const post = (p) => { try { handler.postMessage(JSON.stringify(p)); } catch (_) {} };

  window.fetch = function(input, init) {
    let url = null;
    try { url = new URL(typeof input === 'string' ? input : (input && input.url) || '', window.location.href); } catch (_) {}
    if (!url || url.origin !== window.location.origin) return origFetch(input, init);
    const path = url.pathname;
    let reqUser = '', reqPass = '';
    if (path === '/api/auth/login' && init && typeof init.body === 'string') {
      try {
        const b = JSON.parse(init.body);
        if (b && typeof b.username === 'string') reqUser = b.username;
        if (b && typeof b.password === 'string') reqPass = b.password;
      } catch (_) {}
    }
    const promise = origFetch(input, init);
    if (path === '/api/auth/login') {
      promise.then((r) => {
        if (!r || !r.ok) return;
        r.clone().json().then((j) => {
          const u = (j && j.data && typeof j.data.username === 'string') ? j.data.username : reqUser;
          if (u) post({ type: 'login', username: u, password: reqPass });
        }).catch(() => { if (reqUser) post({ type: 'login', username: reqUser, password: reqPass }); });
      }).catch(() => {});
    } else if (path === '/api/auth/logout') {
      promise.finally(() => { post({ type: 'logout' }); });
    } else if (path === '/api/auth/me') {
      promise.then((r) => {
        if (!r) return;
        if (r.status === 401) { post({ type: 'unauth' }); return; }
        if (!r.ok) return;
        r.clone().json().then((j) => {
          const u = j && j.data && typeof j.data.username === 'string' ? j.data.username : '';
          if (u) post({ type: 'me', username: u });
        }).catch(() => {});
      }).catch(() => {});
    }
    return promise;
  };

  if (window.top !== window.self) return;
  if (window.location.protocol !== 'http:' && window.location.protocol !== 'https:') return;

  const STYLE_ID = 'gw-desktop-style';
  const STYLE_TEXT = `
.gw-codex-card { margin-top: auto; margin-bottom: 10px; padding: 10px 10px 8px; border-radius: 12px; background: rgba(255, 255, 255, 0.72); border: 1px solid #d9e2ef; display: flex; flex-direction: column; gap: 8px; box-sizing: border-box; font-family: var(--font-sans, "PingFang SC", -apple-system, BlinkMacSystemFont, sans-serif); }
.gw-codex-card * { box-sizing: border-box; } .gw-codex-card + .sidebar-user-card { margin-top: 0 !important; }
.gw-codex-head { display: flex; align-items: center; justify-content: space-between; gap: 6px; min-height: 20px; }
.gw-codex-title { font-size: 12px; font-weight: 600; line-height: 1.3; color: var(--color-text-primary, #18232d); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.gw-codex-primary { width: 100%; height: 32px; padding: 0 10px; border: none; border-radius: 8px; background: var(--color-primary, #2563eb); color: #ffffff; font-family: inherit; font-size: 12px; font-weight: 600; line-height: 1; cursor: pointer; display: inline-flex; align-items: center; justify-content: center; white-space: nowrap; transition: background-color 0.15s ease, opacity 0.15s ease; }
.gw-codex-primary:hover:not(:disabled) { background: var(--color-primary-hover, #1d4ed8); } .gw-codex-primary:disabled { opacity: 0.65; cursor: not-allowed; }
.gw-codex-actions { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; }
.gw-codex-btn { width: 100%; min-width: 0; height: 28px; padding: 0 6px; border-radius: 8px; border: 1px solid var(--color-border-default, #dce2e8); background: #ffffff; color: var(--color-text-secondary, #4b5865); font-family: inherit; font-size: 12px; font-weight: 500; line-height: 1; cursor: pointer; display: inline-flex; align-items: center; justify-content: center; white-space: nowrap; transition: background-color 0.15s ease, border-color 0.15s ease, color 0.15s ease; }
.gw-codex-btn:hover:not(:disabled) { background: #f3f6fb; border-color: #c5d1e0; color: var(--color-text-primary, #18232d); }
.gw-codex-btn.is-danger:hover:not(:disabled) { background: #fef2f2; border-color: #fecaca; color: #b91c1c; }
.gw-codex-btn:disabled { opacity: 0.55; cursor: not-allowed; } .gw-label-short { display: none; }
.sidebar.is-collapsed .gw-codex-card { padding: 8px 6px; gap: 6px; } .sidebar.is-collapsed .gw-codex-head { display: none; }
.sidebar.is-collapsed .gw-codex-actions { grid-template-columns: 1fr; } .sidebar.is-collapsed .gw-codex-primary, .sidebar.is-collapsed .gw-codex-btn { width: 100%; padding: 0; }
.sidebar.is-collapsed .gw-label-full { display: none; } .sidebar.is-collapsed .gw-label-short { display: inline; }
.gw-codex-primary:focus-visible, .gw-codex-btn:focus-visible { outline: 2px solid var(--color-primary, #2563eb); outline-offset: 1px; }
`;

  const state = { busy: false };
  let card = null, primaryBtn = null, primaryFull = null, diagnoseBtn = null, clearBtn = null;
  let syncScheduled = false;

  const sendAction = (action) => { if (!state.busy) post({ type: 'action', action }); };
  const el = (tag, cls, text) => {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text) node.textContent = text;
    return node;
  };
  const makeActionBtn = (cls, fullText, shortText, action) => {
    const btn = el('button', cls);
    btn.type = 'button';
    btn.title = fullText;
    const full = el('span', 'gw-label-full', fullText);
    btn.append(full, el('span', 'gw-label-short', shortText));
    btn.addEventListener('click', () => sendAction(action));
    return { btn, full };
  };
  const ensureStyle = () => {
    const host = document.head || document.documentElement;
    if (!host || document.getElementById(STYLE_ID)) return;
    const style = el('style', '', STYLE_TEXT);
    style.id = STYLE_ID;
    host.appendChild(style);
  };
  const ensureCard = () => {
    if (card) return card;
    card = el('section', 'gw-codex-card');
    card.setAttribute('aria-label', '本机 Codex');
    const head = el('div', 'gw-codex-head');
    head.append(el('span', 'gw-codex-title', '本机 Codex'));
    const primary = makeActionBtn('gw-codex-primary', '一键配置 Codex', '配', 'configure');
    primaryBtn = primary.btn;
    primaryFull = primary.full;
    const actions = el('div', 'gw-codex-actions');
    diagnoseBtn = makeActionBtn('gw-codex-btn', '检测冲突', '检', 'diagnose').btn;
    clearBtn = makeActionBtn('gw-codex-btn is-danger', '清理代理', '清', 'clear').btn;
    actions.append(diagnoseBtn, clearBtn);
    card.append(head, primaryBtn, actions);
    return card;
  };
  const applyState = () => {
    const busy = !!state.busy;
    if (primaryBtn) { primaryBtn.disabled = busy; primaryFull.textContent = busy ? '配置中…' : '一键配置 Codex'; }
    if (diagnoseBtn) diagnoseBtn.disabled = busy;
    if (clearBtn) clearBtn.disabled = busy;
  };
  const syncUi = () => {
    ensureStyle();
    const sidebar = document.querySelector('aside.sidebar');
    const userCard = sidebar ? sidebar.querySelector('.sidebar-user-card') : null;
    if (sidebar && userCard && userCard.parentNode) {
      const targetCard = ensureCard();
      if (targetCard.parentNode !== userCard.parentNode || targetCard.nextElementSibling !== userCard) {
        userCard.parentNode.insertBefore(targetCard, userCard);
      }
      applyState();
      return;
    }
    if (card && card.parentNode) card.remove();
  };
  const scheduleSync = () => {
    if (syncScheduled) return;
    syncScheduled = true;
    requestAnimationFrame(() => { syncScheduled = false; syncUi(); });
  };

  window.__gwDesktopReceive = (msg) => {
    if (!msg || typeof msg.type !== 'string') return;
    if (msg.type === 'state') {
      state.busy = !!msg.busy;
      applyState();
    } else if (msg.type === 'open_password_modal' && window.__gwDesktopModals) {
      window.__gwDesktopModals.openPassword(
        typeof msg.username === 'string' ? msg.username : '',
        (username, password) => post({ type: 'password_submit', username, password }),
        () => post({ type: 'password_cancel' })
      );
    } else if (msg.type === 'open_report_modal' && window.__gwDesktopModals) {
      window.__gwDesktopModals.openReport(
        typeof msg.title === 'string' ? msg.title : 'AI 网关',
        typeof msg.report === 'string' ? msg.report : '',
        msg.ok !== false
      );
    }
  };

  const observer = new MutationObserver(scheduleSync);
  const startObserve = () => {
    if (document.documentElement) observer.observe(document.documentElement, { childList: true, subtree: true });
    syncUi();
  };
  if (document.documentElement) {
    startObserve();
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', syncUi, { once: true });
  } else {
    document.addEventListener('DOMContentLoaded', startObserve, { once: true });
  }
  post({ type: 'ready' });
})();
"""#
}
