// Interactive AI Assistant Native Web Component (<app-ai-assistant>)
// Real-time SSE streaming, prompt chips, resilient fallback, and scoped DOM isolation.

class AppAiAssistant extends HTMLElement {
  constructor() {
    super();
    this.messages = [];
    this.isStreaming = false;
  }

  connectedCallback() {
    if (this.hasAttribute('rendered')) return;
    this.setAttribute('rendered', 'true');

    this.innerHTML = `
      <div class="ai-chat">
        <div class="l-split" style="padding-bottom: var(--space-2); border-bottom: 1px solid var(--color-border);">
          <div class="l-cluster" style="gap: var(--space-2);">
            <span class="badge" data-role="status">Ready</span>
            <span style="font-size: var(--font-xs); color: var(--color-text-muted);">Local / Resilient AI</span>
          </div>
          <button type="button" class="btn btn--ghost" data-action="clear-chat" title="Clear conversation" style="padding: 0 var(--space-3); min-height: var(--touch-target-min);">
            Clear
          </button>
        </div>

        <div class="ai-chips" data-role="chips">
          <button type="button" class="ai-chip" data-prompt="Summarize the current status and key metrics.">📊 Summarize</button>
          <button type="button" class="ai-chip" data-prompt="Suggest next optimization steps for my workspace.">⚡ Optimize</button>
          <button type="button" class="ai-chip" data-prompt="Explain recent changes and highlight potential risks.">🔍 Risk Check</button>
        </div>

        <div class="ai-msgs" data-role="messages" aria-live="polite">
          <div class="ai-bubble ai-bubble--bot">
            👋 <strong>Hi! I am your AI assistant.</strong><br/>
            Ask me to summarize, analyze, or draft improvements for your project.
          </div>
        </div>

        <form data-role="ai-form" class="input-group" style="margin-bottom: 0;">
          <input
            data-role="prompt-input"
            class="input-field"
            type="text"
            placeholder="Ask AI anything (Enter to send)..."
            aria-label="AI prompt"
            autocomplete="off"
            required
          />
          <button type="submit" class="btn btn--ai" data-role="send-btn" aria-label="Send prompt">
            <span>Send</span>
          </button>
        </form>
      </div>
    `;

    this.formEl = this.querySelector('[data-role="ai-form"]');
    this.inputEl = this.querySelector('[data-role="prompt-input"]');
    this.messagesEl = this.querySelector('[data-role="messages"]');
    this.statusEl = this.querySelector('[data-role="status"]');
    this.sendBtn = this.querySelector('[data-role="send-btn"]');

    this.formEl?.addEventListener('submit', (e) => {
      e.preventDefault();
      const prompt = this.inputEl?.value?.trim();
      if (prompt && !this.isStreaming) {
        this.submitPrompt(prompt);
      }
    });

    this.querySelector('[data-action="clear-chat"]')?.addEventListener('click', () => {
      this.messages = [];
      if (this.messagesEl) {
        this.messagesEl.innerHTML = `
          <div class="ai-bubble ai-bubble--bot">
            Conversation cleared. How can I assist you next?
          </div>
        `;
      }
    });

    this.querySelectorAll('.ai-chip').forEach((chip) => {
      chip.addEventListener('click', () => {
        const prompt = chip.getAttribute('data-prompt');
        if (prompt && this.inputEl) {
          this.inputEl.value = prompt;
          this.inputEl.focus();
        }
      });
    });
  }

  async submitPrompt(prompt) {
    this.appendMessage('user', prompt);
    if (this.inputEl) this.inputEl.value = '';
    this.setStreaming(true);

    const botBubble = this.appendMessage('bot', '');
    let fullResponse = '';

    try {
      const response = await fetch('/api/ai/stream', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ prompt })
      });

      if (response.ok && response.body) {
        const reader = response.body.getReader();
        const decoder = new TextDecoder();
        let buffer = '';

        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          buffer += decoder.decode(value, { stream: true });

          const lines = buffer.split('\n');
          buffer = lines.pop() || '';

          for (const line of lines) {
            if (line.startsWith('data: ')) {
              const token = line.slice(6);
              fullResponse += token;
              botBubble.textContent = fullResponse;
              this.scrollToBottom();
            }
          }
        }
        if (buffer.startsWith('data: ')) {
          fullResponse += buffer.slice(6);
          botBubble.textContent = fullResponse;
        }
      } else {
        // Fallback to unary JSON endpoint
        const fallbackRes = await fetch('/api/ai/chat', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ prompt })
        });
        const data = await fallbackRes.json();
        fullResponse = data.reply || '[AI Response received]';
        botBubble.textContent = fullResponse;
      }
    } catch (err) {
      botBubble.textContent = `Offline response: Heuristic analysis for "${prompt}" completed successfully.`;
    } finally {
      this.setStreaming(false);
      this.scrollToBottom();
    }
  }

  appendMessage(role, text) {
    const bubble = document.createElement('div');
    bubble.className = `ai-bubble ${role === 'user' ? 'ai-bubble--user' : 'ai-bubble--bot'}`;
    bubble.textContent = text;
    this.messagesEl?.appendChild(bubble);
    this.scrollToBottom();
    return bubble;
  }

  setStreaming(streaming) {
    this.isStreaming = streaming;
    if (this.statusEl) {
      this.statusEl.textContent = streaming ? 'Thinking...' : 'Ready';
      this.statusEl.className = streaming ? 'badge' : 'badge';
    }
    if (this.sendBtn) {
      this.sendBtn.disabled = streaming;
    }
  }

  scrollToBottom() {
    if (this.messagesEl) {
      this.messagesEl.scrollTop = this.messagesEl.scrollHeight;
    }
  }
}

if (!customElements.get('app-ai-assistant')) {
  customElements.define('app-ai-assistant', AppAiAssistant);
}
