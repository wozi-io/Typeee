    <section class="hero" aria-labelledby="headline">
      <div class="pitch">
        <h1 id="headline">$headline</h1>
        <p class="intro"><span>$intro</span><br> <span>$introMac</span></p>
        <div class="cta">
          <a class="button" href="$ctaLink">$cta</a>
          <p>$ctaNote</p>
        </div>
      </div>

      <div class="demo" id="demo" role="group" aria-label="$demo">
        <div class="hero-art">
          <svg class="face" width="100" height="100" viewBox="0 0 80 80" aria-hidden="true">
            <use href="${root}assets/icon.svg?h=474fb3e2#smile"/>
            <use class="caret" href="${root}assets/icon.svg?h=474fb3e2#caret"/>
          </svg>
          <svg width="44" height="42" viewBox="0 0 44 42" fill="none" aria-hidden="true">
            <path d="M5 16 10 3m6 20L33 9m-8 24 14-2" stroke="currentColor" stroke-width="5" stroke-linecap="round"/>
          </svg>
        </div>
        <div class="window">
          <div class="toolbar" aria-hidden="true">
            <span class="lights"><i></i><i></i><i></i></span>
            <span class="document-title">$untitled <span>— $edited</span></span>
          </div>
          <div class="message"><p aria-live="polite" aria-atomic="true">$sample<i></i></p>$sizers</div>
          <div class="hud" hidden>
            <img class="face" width="32" height="32" src="${root}assets/working.svg" alt="">
            <span role="status"></span>
            <button type="button" id="undo" hidden>$undo</button>
          </div>
        </div>
        <div class="actions">
          <button class="key shuffle" type="button" title="$shuffle" aria-label="$shuffle" hidden>
            <span class="keycap">
              <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 6h2c7 0 9 12 16 12h2m-3.5-3.5L22 18l-3.5 3.5M2 18h2c2.1 0 3.8-1.2 5.4-3m5.2-6C16.2 7.2 17.9 6 20 6h2m-3.5-3.5L22 6l-3.5 3.5"/></svg>
            </span>
          </button>
          <button class="key shortcut" type="button" hidden>
            <kbd class="keycap">
              <svg width="20" height="20" viewBox="0 0 20 20" fill="none" aria-hidden="true"><path d="M6 17v-6H2l8-8.5 8 8.5h-4v6z" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/></svg>
              <span>$keyLabel</span>
              <span class="indicators" aria-hidden="true"></span>
            </kbd>
          </button>
          <button type="button" class="key primary" id="action" hidden><span class="keycap">$tryIt</span></button>
          <noscript><a href="#how-it-works">$how ↓</a></noscript>
        </div>
      </div>
    </section>

    <section class="steps section" id="how-it-works" aria-labelledby="steps-title">
      <h2 id="steps-title">$how</h2>
      <ol>
        <li>
          <div class="mini selection" aria-hidden="true"><p>$mini</p></div>
          <h3>$write</h3>
          <p>$select</p>
        </li>
        <li>
          <div class="mini keys" aria-hidden="true">
            <span class="key"><kbd class="keycap">$shift <svg width="20" height="20" viewBox="0 0 20 20" fill="none" aria-hidden="true"><path d="M6 17v-6H2l8-8.5 8 8.5h-4v6z" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/></svg></kbd></span>
            <span class="key"><kbd class="keycap">$shift <svg width="20" height="20" viewBox="0 0 20 20" fill="none" aria-hidden="true"><path d="M6 17v-6H2l8-8.5 8 8.5h-4v6z" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/></svg></kbd></span>
          </div>
          <h3>$trigger</h3>
          <p>$proofread</p>
        </li>
        <li>
          <div class="mini" aria-hidden="true">
            <div class="hud fixed"><img class="face" src="${root}assets/fixed.svg" alt="" width="32" height="32">$fixed<span class="undo">$undo</span></div>
          </div>
          <h3>$keep</h3>
          <p>$restore</p>
        </li>
      </ol>
    </section>

    <div id="privacy" class="principles section">
      <section aria-labelledby="privacy-heading">
        <svg width="28" height="28" viewBox="0 0 24 24" fill="none" aria-hidden="true"><rect x="3" y="10" width="18" height="13" rx="4" fill="currentColor"/><path d="M6.5 11V8a5.5 5.5 0 1 1 11 0v3" stroke="currentColor" stroke-width="2.7"/><path d="M12 15v3" stroke="white" stroke-width="2.4" stroke-linecap="round"/></svg>
        <h2 id="privacy-heading">$privacyFirst</h2>
        <p>$direct</p>
        <p>$local</p>
        <a class="text-link" href="${linkBase}privacy.html">$dataLink <svg width="15" height="15" viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4 12 12 4m-8 0h8v8" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg></a>
      </section>
      <section aria-labelledby="open-heading">
        <svg width="20" height="20" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M8 0C3.58 0 0 3.58 0 8a8 8 0 0 0 5.47 7.59c.4.07.55-.17.55-.38l-.01-1.49c-2.23.48-2.7-.94-2.7-.94-.36-.92-.89-1.17-.89-1.17-.73-.5.06-.49.06-.49.8.06 1.22.83 1.22.83.72 1.23 1.88.87 2.34.67.07-.52.28-.87.51-1.07-1.78-.2-3.65-.89-3.65-3.95 0-.88.31-1.59.82-2.15-.08-.2-.35-1.01.08-2.12 0 0 .67-.21 2.2.82a7.66 7.66 0 0 1 4 0c1.53-1.03 2.2-.82 2.2-.82.43 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.74-3.66 3.94.29.25.54.74.54 1.49l-.01 2.18c0 .21.15.46.55.38A8 8 0 0 0 16 8a8 8 0 0 0-8-8Z"/></svg>
        <h2 id="open-heading">$openSource</h2>
        <p>$license</p>
        <p>$release</p>
        <a class="text-link" href="https://github.com/wozi-io/Typeee">$githubLink <svg width="15" height="15" viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4 12 12 4m-8 0h8v8" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg></a>
      </section>
    </div>

    <section class="faq section" id="faq" aria-labelledby="questions">
      <h2 id="questions">$faqTitle</h2>
      <details>
        <summary>$getQ</summary>
        <p>$getA</p>
      </details>
      <details>
        <summary>$macQ</summary>
        <p>$macA</p>
        <p>$plain</p>
      </details>
      <details>
        <summary>$providerQ</summary>
        <p>$providerA</p>
      </details>
      <details>
        <summary>$readerQ</summary>
        <p>$readerA</p>
        <p>$cancel</p>
      </details>
      <details>
        <summary>$shortcutQ</summary>
        <p>$shortcutA</p>
      </details>
      <details>
        <summary>$learnQ</summary>
        <p>$learnA</p>
      </details>
    </section>

    <div class="closing">
      <img class="face" src="${root}assets/fixed.svg" alt="" width="84" height="84">
      <div class="cta">
        <a class="button" href="$ctaLink">$cta</a>
        <p>$ctaNote</p>
      </div>
    </div>

    <script type="application/json" id="sample-data">$sampleData</script>
