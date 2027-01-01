<script setup lang="ts">
import { computed, ref } from "vue";
import { withBase } from "vitepress";

const modes = {
  record: {
    label: "Record",
    display: "REC ●",
    network: "NETWORK ON",
    note: "Your app talks to the real servers. Each test that passes is saved to its own file.",
  },
  replay: {
    label: "Replay",
    display: "PLAY ▶",
    network: "NO NETWORK",
    note: "Every response comes from the recordings. A request that was not recorded is blocked and listed at the end.",
  },
};
type Mode = keyof typeof modes;

const mode = ref<Mode>("replay");
const current = computed(() => modes[mode.value]);
</script>

<template>
  <div class="home">
    <section class="hero">
      <div class="copy">
        <h1>Record your UI tests once. Replay them without a network.</h1>
        <p class="lede">
          simvcr saves the network traffic of your UI tests in the iOS
          Simulator, one recording per test, and answers from it later. Your app
          is not changed.
        </p>
        <div class="actions">
          <a class="button" :href="withBase('/getting-started')">Get started</a>
          <a :href="withBase('/how-it-works')">How it works</a>
        </div>
      </div>
      <div class="deck">
        <div class="screen" :class="mode">
          <p class="osd">
            <span>{{ current.display }}</span
            ><span>{{ current.network }}</span>
          </p>
          <img
            :src="withBase('/tape.svg')"
            width="520"
            height="260"
            alt="A video cassette in the shape of an iPhone"
          />
        </div>
        <div class="controls" role="group" aria-label="Show a command">
          <button
            v-for="(item, key) in modes"
            :key="key"
            type="button"
            :aria-pressed="mode === key"
            @click="mode = key"
          >
            {{ item.label }}
          </button>
        </div>
        <div aria-live="polite">
          <pre
            class="command"
          ><code>simvcr {{ mode }} --dir Recordings -- xcodebuild test …</code></pre>
          <p class="note">{{ current.note }}</p>
        </div>
      </div>
    </section>

    <section class="facts">
      <article>
        <h2>Nothing to add to your app</h2>
        <p>
          One line in the base class of your UI tests is enough. Requests from
          <code>URLSession</code>, background sessions and
          <code>WKWebView</code> are recorded.
        </p>
        <a :href="withBase('/getting-started')">Set it up</a>
      </article>
      <article>
        <h2>Responses in the recorded order</h2>
        <p>
          If a test loads <code>/users</code> three times, it gets the three
          responses it got while recording, one after the other.
        </p>
        <a :href="withBase('/replay')">See how requests are matched</a>
      </article>
      <article>
        <h2>Gaps are blocked and listed</h2>
        <p>
          If a request has no recording, the app sees it as offline, and simvcr
          lists it by host at the end. With <code>--strict</code> it fails the
          test, with <code>--record-missing</code> it is recorded.
        </p>
        <a :href="withBase('/replay#when-there-is-no-response-left')"
          >See what happens to gaps</a
        >
      </article>
      <article>
        <h2>Your Mac stays as it is</h2>
        <p>
          Only the simulator is pointed to simvcr. The Mac’s own proxy and trust
          settings are not touched.
        </p>
        <a :href="withBase('/how-it-works')">See what is changed</a>
      </article>
    </section>
  </div>
</template>

<style scoped>
.home {
  max-width: 1240px;
  margin: auto;
  padding: 56px 40px 88px;
}
.hero {
  display: grid;
  grid-template-columns: 1fr 1.1fr;
  gap: 64px;
  align-items: center;
}
.copy,
.deck {
  min-width: 0;
}
.home h1 {
  margin: 0;
  font-size: clamp(2.3rem, 4vw, 3.5rem);
  font-weight: 600;
  line-height: 1.08;
  letter-spacing: -0.045em;
  text-wrap: balance;
}
.home .lede {
  max-width: 34em;
  margin: 28px 0 32px;
  font-size: 1.125rem;
  line-height: 1.7;
}
.actions {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 24px;
}
.home a.button {
  padding: 12px 22px;
  border-radius: 6px;
  background: var(--simvcr-accent);
  color: var(--simvcr-accent-ink);
  font-weight: 600;
  text-decoration: none;
}
.home a.button:hover {
  background: var(--simvcr-accent-2);
}
.screen {
  padding: 24px 28px 36px;
  border-radius: 18px;
  background:
    repeating-linear-gradient(#0002 0 2px, transparent 2px 4px),
    var(--simvcr-screen);
}
.screen img {
  display: block;
  width: 86%;
  height: auto;
  margin: 20px auto 0;
}
.home .osd {
  display: flex;
  justify-content: space-between;
  gap: 16px;
  margin: 0;
  color: #fff;
  font-family: var(--simvcr-mono);
  font-size: 1.125rem;
  font-weight: 700;
}
.controls {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 10px;
  margin-top: 14px;
}
.controls button {
  padding: 10px;
  border: 1px solid var(--simvcr-line);
  border-radius: 6px;
  background: var(--simvcr-bg-alt);
  color: var(--simvcr-text);
  font-weight: 600;
}
.controls button:hover {
  border-color: var(--simvcr-accent);
}
.controls button[aria-pressed="true"] {
  border-color: var(--simvcr-accent);
  box-shadow: inset 0 -4px var(--simvcr-accent);
}
.command {
  margin: 20px 0 0;
  overflow-x: auto;
  font-size: 0.875rem;
}
.home .command code {
  padding: 0;
  background: none;
  color: var(--simvcr-text);
}
.home .note {
  min-height: 3.2em;
  margin: 8px 0 0;
  font-size: 0.9375rem;
  line-height: 1.6;
}
.facts {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 48px 80px;
  margin-top: 80px;
}
.home h2 {
  margin: 0 0 12px;
  padding: 0;
  border: 0;
  font-size: 1.5rem;
  font-weight: 600;
  line-height: 1.25;
}
.facts p {
  margin: 0 0 14px;
}
@media (max-width: 960px) {
  .hero {
    grid-template-columns: minmax(0, 1fr);
    gap: 44px;
  }
}
@media (max-width: 640px) {
  .home {
    padding: 32px 24px 56px;
  }
  .facts {
    grid-template-columns: minmax(0, 1fr);
    gap: 36px;
    margin-top: 48px;
  }
  .screen {
    padding: 16px 16px 24px;
  }
}
</style>
