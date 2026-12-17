// AI assistant (<app-ai-assistant>): streams POST /api/ai/stream (SSE), falls back to POST /api/ai/chat,
// aborts in-flight requests when removed. Multi-turn: the last 20 turns travel with each request (the server is
// stateless); the server-side agent can call the slices' tools (try "list" or "find <words>"). The log is aria-busy while streaming, so screen readers announce
// each finished reply once instead of every token.

const GREETING = '👋 Hi! Ask about your data ("list", "find <words>", "add <title>") or for a summary or draft.';
const MAX_TURNS = 20;
const CHIPS = [
  ['📋 List items', 'list'],
  ['⚡ Optimize', 'Suggest next optimization steps for my workspace.'],
  ['🔍 Risk check', 'Explain recent changes and highlight potential risks.']
];

const post = (url, payload, signal) =>
  fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload), signal });

// ProblemDetails (validation: the first field error) -> Error with a readable message.
const problem = async (res) => {
  const body = await res.json().catch(() => ({}));
  return new Error(Object.values(body.errors ?? {})[0]?.[0] ?? body.detail ?? body.title ?? `HTTP ${res.status}`);
};

class AppAiAssistant extends HTMLElement {
  #abort = null;
  #history = []; // [{ role: 'user' | 'assistant', text }]

  connectedCallback() {
    if (this.messagesEl) return; // re-attached (e.g. moved into a drawer): keep state
    this.innerHTML = `
      <div class="ai-chat">
        <div class="l-split ai-chat__bar">
          <div class="l-cluster">
            <span class="badge" data-role="status">Ready</span>
            <span class="ai-chat__hint">Local / resilient AI</span>
          </div>
          <button type="button" class="btn btn--ghost" data-action="clear">Clear</button>
        </div>
        <div class="ai-chips">
          ${CHIPS.map(([label, prompt]) => `<button type="button" class="ai-chip" data-prompt="${prompt}">${label}</button>`).join('')}
        </div>
        <div class="ai-msgs" data-role="messages" role="log" aria-label="Conversation"></div>
        <form class="input-group ai-chat__form">
          <input class="input-field" type="text" placeholder="Ask AI anything…" aria-label="AI prompt" autocomplete="off" required />
          <button type="submit" class="btn btn--ai">Send</button>
        </form>
      </div>`;

    this.messagesEl = this.querySelector('[data-role="messages"]');
    this.statusEl = this.querySelector('[data-role="status"]');
    this.inputEl = this.querySelector('input');
    this.sendBtn = this.querySelector('[type="submit"]');
    this.addMessage('bot', GREETING);

    this.querySelector('form').addEventListener('submit', (e) => {
      e.preventDefault();
      const prompt = this.inputEl.value.trim();
      if (prompt && !this.#abort) this.submit(prompt);
    });
    this.querySelector('[data-action="clear"]').addEventListener('click', () => {
      this.#abort?.abort();
      this.messagesEl.replaceChildren();
      this.#history = [];
      this.addMessage('bot', 'Conversation cleared. How can I help next?');
    });
    this.querySelector('.ai-chips').addEventListener('click', (e) => {
      const prompt = e.target.closest('[data-prompt]')?.dataset.prompt;
      if (prompt) { this.inputEl.value = prompt; this.inputEl.focus(); }
    });
  }

  disconnectedCallback() {
    this.#abort?.abort();
  }

  // decision = { token, approved }: continues a tool call the server held for approval (same prompt, unary only).
  async submit(prompt, decision = null) {
    const abort = (this.#abort = new AbortController());
    if (!decision) { this.addMessage('user', prompt); this.inputEl.value = ''; }
    const bubble = this.addMessage('bot', '');
    this.setBusy(true);
    const payload = { prompt, history: this.#history.slice(-MAX_TURNS), ...(decision && { decision }) };
    let offline = false;
    try {
      const reply = (decision ? null : await this.stream(payload, abort.signal, (text) => { bubble.textContent = text; this.scrollToEnd(); }))
        ?? (await this.unary(payload, abort.signal));
      bubble.textContent = reply.text;
      offline = reply.offline;
      if (reply.approval) return this.askApproval(bubble, prompt, reply.approval); // history waits for the outcome
      // Only completed exchanges join the history; the server caps each turn at 4000 characters.
      this.#history.push({ role: 'user', text: prompt }, { role: 'assistant', text: bubble.textContent.slice(0, 4000) });
      this.#history = this.#history.slice(-MAX_TURNS);
    } catch (err) {
      if (err.name === 'AbortError') return;
      bubble.classList.add('ai-bubble--error');
      bubble.textContent = `AI unavailable: ${err.message}`;
    } finally {
      if (this.#abort === abort) this.#abort = null;
      this.setBusy(false);
      // Say so when the offline fallback answered: a provider outage must not look like a normal reply.
      if (offline) this.statusEl.textContent = 'Answered offline (AI provider unavailable)';
      this.scrollToEnd();
    }
  }

  // A data-changing tool call waits for the user. The token goes back unchanged: the server signed the call.
  askApproval(bubble, prompt, { token, tool, arguments: args }) {
    bubble.textContent = `Allow ${tool} ${JSON.stringify(args ?? {})}?`;
    const bar = document.createElement('div');
    bar.className = 'l-cluster ai-approval';
    for (const [label, approved] of [['Approve', true], ['Deny', false]]) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = approved ? 'btn btn--ai' : 'btn btn--ghost';
      btn.textContent = label;
      btn.addEventListener('click', () => { if (this.#abort) return; bar.remove(); this.submit(prompt, { token, approved }); });
      bar.append(btn);
    }
    bubble.append(bar);
  }

  // Returns { text, offline, approval }, or null only when there is no stream route (404/405): then /chat answers.
  // Any other error (429, 504, 400) is thrown, so a rate-limited request is never spent twice.
  async stream(payload, signal, onText) {
    const res = await post('/api/ai/stream', payload, signal);
    if (res.status === 404 || res.status === 405 || (res.ok && !res.body)) return null;
    if (!res.ok) throw await problem(res);
    const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
    let buffer = '';
    let text = '';
    let offline = false;
    let approval = null;
    for (;;) {
      const { done, value } = await reader.read();
      buffer = (buffer + (value ?? '')).replace(/\r\n?/g, '\n');
      const events = buffer.split('\n\n');
      buffer = done ? '' : events.pop();
      for (const event of events) {
        // SSE: an event's data is its `data:` lines joined by newlines (one optional space after the colon).
        const lines = event.split('\n');
        const type = lines.find((l) => l.startsWith('event:'))?.slice(6).trim();
        const data = lines.filter((l) => l.startsWith('data:')).map((l) => l.slice(l.startsWith('data: ') ? 6 : 5));
        if (type === 'fallback') offline = true;
        else if (type === 'approval') approval = JSON.parse(data.join('\n'));
        else if (data.length) { text += data.join('\n'); onText(text); }
      }
      if (done) return { text, offline, approval };
    }
  }

  async unary(payload, signal) {
    const res = await post('/api/ai/chat', payload, signal);
    if (!res.ok) throw await problem(res);
    const body = await res.json();
    return { text: body.reply ?? '', offline: body.fallback === true, approval: body.approval ?? null };
  }

  addMessage(role, text) {
    const bubble = document.createElement('div');
    bubble.className = `ai-bubble ai-bubble--${role}`;
    bubble.textContent = text;
    this.messagesEl.append(bubble);
    this.scrollToEnd();
    return bubble;
  }

  setBusy(busy) {
    this.messagesEl.setAttribute('aria-busy', String(busy));
    this.statusEl.textContent = busy ? 'Thinking…' : 'Ready';
    this.sendBtn.disabled = busy;
  }

  scrollToEnd() {
    this.messagesEl.scrollTop = this.messagesEl.scrollHeight;
  }
}

if (!customElements.get('app-ai-assistant')) customElements.define('app-ai-assistant', AppAiAssistant);
