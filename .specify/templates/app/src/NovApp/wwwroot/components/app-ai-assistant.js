// AI assistant (<app-ai-assistant>): an AG-UI client (https://docs.ag-ui.com) for POST /api/ai/agui. The thread lives
// here: the last 20 turns travel with each run (the server is stateless). The server-side agent can call the slices'
// tools ("list", "find <words>", "add <title>"); a data-changing call ends the run with an interrupt, and the user's
// Approve/Deny resumes it in a new run. In-flight runs abort when the element is removed. The log is aria-busy while
// streaming, so screen readers announce each finished reply once instead of every token.

const GREETING = '👋 Hi! Ask about your data ("list", "find <words>", "add <title>") or for a summary or draft.';
const MAX_TURNS = 20;
const OFFLINE_MODEL = 'offline-v1'; // DeterministicFallbackChatClient.ModelId, reported as RUN_FINISHED usage[].model
const CHIPS = [
  ['📋 List items', 'list'],
  ['⚡ Optimize', 'Suggest next optimization steps for my workspace.'],
  ['🔍 Risk check', 'Explain recent changes and highlight potential risks.']
];

// randomUUID needs a secure context (HTTPS or localhost); plain-HTTP LAN testing gets the fallback.
const newId = () => crypto.randomUUID?.() ?? `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`;

// ProblemDetails (validation: the first field error) -> Error with a readable message.
const problem = async (res) => {
  const body = await res.json().catch(() => ({}));
  return new Error(Object.values(body.errors ?? {})[0]?.[0] ?? body.detail ?? body.title ?? `HTTP ${res.status}`);
};

class AppAiAssistant extends HTMLElement {
  #abort = null;
  #history = []; // AG-UI messages: { id, role: 'user' | 'assistant', content }
  #threadId = newId();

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
          <input class="input-field" type="text" placeholder="Ask AI anything…" aria-label="AI prompt" autocomplete="off" required maxlength="4000" />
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
      this.#threadId = newId();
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

  // resume = AG-UI resume entries: answers the previous run's interrupts (same prompt, same thread, new run).
  async submit(prompt, resume = null) {
    const abort = (this.#abort = new AbortController());
    if (!resume) { this.addMessage('user', prompt); this.inputEl.value = ''; }
    const bubble = this.addMessage('bot', '');
    this.setBusy(true);
    const messages = [...this.#history.slice(-MAX_TURNS), { id: newId(), role: 'user', content: prompt }];
    let offline = false;
    try {
      const input = { threadId: this.#threadId, runId: newId(), messages, tools: [], context: [], ...(resume && { resume }) };
      const run = await this.run(input, abort.signal, (text) => { bubble.textContent = text; this.scrollToEnd(); });
      bubble.textContent = run.text;
      offline = run.offline;
      if (run.interrupts.length) return this.askApproval(bubble, prompt, run.interrupts); // history waits for the outcome
      // An approved write changed data: slices listening for this reload their lists.
      if (resume?.some((r) => r.payload.approved)) document.dispatchEvent(new CustomEvent('app:data-changed', { detail: { source: 'ai' } }));
      // Only completed exchanges join the history; the server caps each message at 4000 characters.
      this.#history.push(messages.at(-1), { id: newId(), role: 'assistant', content: bubble.textContent.slice(0, 4000) });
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

  // Data-changing tool calls wait for the user; one answer covers every call the run held (AG-UI: no partial resume).
  askApproval(bubble, prompt, interrupts) {
    // "Allow books_create (title: "Oat milk", year: 2001)?": a lone object argument (the request record) is unwrapped.
    const describe = (args = {}) => {
      const values = Object.keys(args).length === 1 && Object.values(args)[0] && typeof Object.values(args)[0] === 'object' ? Object.values(args)[0] : args;
      return Object.entries(values).filter(([, v]) => v != null && v !== '').map(([k, v]) => `${k}: ${JSON.stringify(v)}`).join(', ');
    };
    bubble.textContent = interrupts.map(({ toolCall }) => `Allow ${toolCall.name} (${describe(toolCall.arguments)})?`).join(' ');
    const bar = document.createElement('div');
    bar.className = 'l-cluster ai-approval';
    for (const [label, approved] of [['Approve', true], ['Deny', false]]) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = approved ? 'btn btn--ai' : 'btn btn--ghost';
      btn.textContent = label;
      btn.addEventListener('click', () => {
        if (this.#abort) return;
        bar.remove();
        this.submit(prompt, interrupts.map(({ id, toolCall }) => ({ interruptId: id, status: 'resolved', payload: { approved, toolCall } })));
      });
      bar.append(btn);
    }
    bubble.append(bar);
  }

  // One AG-UI run over SSE. Returns { text, offline, interrupts }. HTTP errors (400, 429, 504), RUN_ERROR and a stream
  // cut before RUN_FINISHED all throw, so a failed run is never retried behind the user's back.
  async run(input, signal, onText) {
    const res = await fetch('/api/ai/agui', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'text/event-stream' }, body: JSON.stringify(input), signal
    });
    if (!res.ok) throw await problem(res);
    const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
    const calls = {}; // toolCallId -> { name, args (JSON text, streamed in deltas) }
    let buffer = '';
    let text = '';
    let finished = null;
    for (;;) {
      const { done, value } = await reader.read();
      buffer = (buffer + (value ?? '')).replace(/\r\n?/g, '\n');
      const blocks = buffer.split('\n\n');
      buffer = done ? '' : blocks.pop();
      for (const block of blocks) {
        // SSE: an event's data is its `data:` lines joined by newlines (one optional space after the colon).
        const data = block.split('\n').filter((l) => l.startsWith('data:')).map((l) => l.slice(l.startsWith('data: ') ? 6 : 5)).join('\n');
        if (!data) continue;
        const e = JSON.parse(data);
        if (e.type === 'TEXT_MESSAGE_CONTENT') { text += e.delta; onText(text); }
        else if (e.type === 'TOOL_CALL_START') calls[e.toolCallId] = { name: e.toolCallName, args: '' };
        else if (e.type === 'TOOL_CALL_ARGS' && calls[e.toolCallId]) calls[e.toolCallId].args += e.delta;
        else if (e.type === 'RUN_ERROR') throw new Error(e.message || 'the agent failed');
        else if (e.type === 'RUN_FINISHED') finished = e;
      }
      if (done) break;
    }
    if (!finished) throw new Error('the reply was cut off (timeout or lost connection)');
    const interrupts = finished.outcome?.type === 'interrupt' ? finished.outcome.interrupts ?? [] : [];
    return {
      text,
      offline: (finished.usage ?? []).some((u) => u.model === OFFLINE_MODEL),
      interrupts: interrupts.map(({ id, toolCallId }) => ({
        id, toolCall: { callId: toolCallId, name: calls[toolCallId]?.name, arguments: JSON.parse(calls[toolCallId]?.args || '{}') }
      }))
    };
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
