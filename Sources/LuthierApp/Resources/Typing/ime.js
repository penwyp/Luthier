/* Native IME bridge. Only final committed text enters the scoring path. */
function makeIME({active, attempt, backspace = () => {}, blocked = () => {}}) {
  const field = document.createElement('textarea');
  const draft = document.createElement('span');
  field.id = 'imeCapture';
  field.lang = 'zh-CN';
  field.rows = 1;
  field.tabIndex = -1;
  field.setAttribute('aria-label', '中文跟打输入');
  field.setAttribute('autocomplete', 'off');
  field.setAttribute('autocorrect', 'off');
  field.setAttribute('autocapitalize', 'off');
  field.spellcheck = false;
  // Keep a real focused editor beside the caret so the system candidate
  // window follows it. display:none would break IME on WebKit.
  field.style.cssText = 'position:fixed;width:2px;height:22px;padding:0;border:0;outline:0;margin:0;opacity:.001;overflow:hidden;resize:none;font-size:16px;line-height:22px;pointer-events:none;';
  draft.id = 'imeDraft';
  draft.setAttribute('aria-hidden', 'true');
  draft.style.cssText = 'position:fixed;pointer-events:none;z-index:15;padding:4px 9px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:min(22em,90vw);font:500 14px/1.4 -apple-system,sans-serif;letter-spacing:.03em;border-radius:7px;border:1px solid #76e5c544;background:#172527;color:var(--mint,#8ce8cc);box-shadow:0 2px 10px #0002';
  field.hidden = draft.hidden = true;
  document.body.append(field, draft);
  let composing = false, enabled = false, echo = null;

  function position() {
    if (!enabled) return;
    const target = document.querySelector('#words .here') || document.getElementById('paper');
    if (!target) return;
    const rect = target.getBoundingClientRect();
    field.style.left = Math.max(0, Math.min(innerWidth - 3, rect.left)) + 'px';
    field.style.top = Math.max(0, Math.min(innerHeight - 24, rect.bottom - 21)) + 'px';
    if (!draft.hidden) {
      draft.style.left = Math.max(5, Math.min(innerWidth - draft.offsetWidth - 6, rect.left)) + 'px';
      const above = rect.top - draft.offsetHeight - 6;
      draft.style.top = (above >= 5 ? above : rect.bottom + 5) + 'px';
    }
  }

  function showDraft(text) {
    draft.textContent = text || '';
    draft.hidden = !text;
    position();
  }

  function clear() {
    composing = false;
    field.value = '';
    draft.textContent = '';
    draft.hidden = true;
  }

  function cancel() {
    // Invalidate before blur: Safari may synchronously dispatch compositionend.
    enabled = false;
    echo = null;
    if (document.activeElement === field) field.blur();
    clear();
    field.hidden = true;
  }

  function sync() {
    if (!active() || document.hidden) {
      if (enabled) cancel();
      return;
    }
    const host = document.fullscreenElement || document.body;
    const container = host === document.documentElement ? document.body : host;
    if (field.parentNode !== container) {
      cancel();
      container.append(field, draft);
    }
    enabled = true;
    field.hidden = false;
    position();
    if (document.activeElement !== field) field.focus({preventScroll:true});
  }

  function submit(text) {
    if (!text || !enabled || !active()) return;
    // Preserve the whole committed selection, including wrong characters.
    for (const char of text.normalize('NFC').replace(/\r\n?/g,'\n')) {
      if (!enabled || !active()) break;
      if(attempt(char)==='blocked')break;
    }
  }

  function reject(e) {
    if (e.cancelable) e.preventDefault();
    if (enabled && active()) blocked();
  }

  field.addEventListener('keydown', e => {
    if (!enabled || !active()) return;
    if (((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'v') ||
        (e.shiftKey && e.key === 'Insert')) {
      reject(e);
      return;
    }
    if (!composing && !e.isComposing) {
      echo = null;
      if (e.key === 'Backspace' && e.keyCode !== 229 && !field.value) {
        e.preventDefault();
        backspace();
        return;
      }
      if (e.repeat && e.keyCode !== 229 && e.key !== 'Backspace') e.preventDefault();
    }
  });
  for (const event of ['paste','drop']) field.addEventListener(event, reject);
  const forbidden = type => /paste|drop|replacement|yank|history/i.test(type || '');
  field.addEventListener('beforeinput', e => {
    if (forbidden(e.inputType)) reject(e);
  });
  field.addEventListener('compositionstart', () => {
    if (!enabled || !active()) return;
    composing = true;
    echo = null;
    showDraft('');
  });
  field.addEventListener('compositionupdate', e => {
    if (!enabled || !active()) return;
    composing = true;
    showDraft(e.data);
  });
  field.addEventListener('compositionend', e => {
    if (!enabled || !active() || !composing) { clear(); return; }
    const text = e.data || '';
    clear();
    // WebKit can emit a second non-composing input after compositionend.
    // A fresh keydown or compositionstart always opens a new transaction.
    echo = text ? {text, time:performance.now()} : null;
    submit(text);
  });
  field.addEventListener('input', e => {
    if (!enabled || !active() || forbidden(e.inputType)) { clear(); return; }
    if (composing || e.isComposing) {
      composing = true;
      showDraft(field.value || e.data);
      return;
    }
    const type = e.inputType || '';
    const text = (type === 'insertLineBreak' || type === 'insertParagraph') ?
      '\n' : (e.data ?? field.value);
    field.value = '';
    if (/^delete/i.test(type) || !text) return;
    if (echo && echo.text === text &&
        (/composition/i.test(type) || performance.now() - echo.time < 55)) {
      echo = null;
      return;
    }
    echo = null;
    submit(text);
  });
  field.addEventListener('blur', () => {
    echo = null;
    clear();
  });
  document.getElementById('paper')?.addEventListener('pointerdown', e => {
    if (!active() || e.target.closest('button,a,input,select')) return;
    e.preventDefault();
    sync();
  });
  document.addEventListener('click', () => queueMicrotask(() => {
    if (active() && document.activeElement === document.body) sync();
  }));
  window.addEventListener('scroll', position, {passive:true, capture:true});
  window.addEventListener('resize', position);
  window.addEventListener('blur', cancel);
  window.addEventListener('focus', sync);
  document.addEventListener('fullscreenchange', sync);
  document.addEventListener('visibilitychange', sync);
  return {sync, cancel, get composing() {return composing;}};
}
