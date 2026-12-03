import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';

export async function checkFactorioNarration(call) {
  await call('Emulation.setFocusEmulationEnabled', {enabled:true});
  const fixture = await readFile(new URL('./fixtures/factorio-447.html', import.meta.url), 'utf8');
  const result = await call('Runtime.evaluate', {expression:`(() => {
    const root = document.createElement('section');
    root.innerHTML = ${JSON.stringify(fixture)};
    document.body.appendChild(root);
    const results = [...root.querySelectorAll('p')].map(p => {
      const text = mathTest.getFullText(p);
      const ranges = ReedahSentence.buildSentenceRanges(text);
      const jobs = ReedahNativeRequestBuilder.buildNarrationJobs(text);
      for (const range of ranges) {
        mathTest.highlightSentence(p, range);
        if (mathTest.getFullText(p) !== text) throw Error('Highlight changed narration text');
        mathTest.clearHighlight();
      }
      return {visible:p.textContent.replace(/\\s+/g,' ').trim(), jobs};
    });
    const style = document.createElement('style');
    style.textContent = '.visually-hidden-always, .focus-label:not(:focus):not(:active) { border: none!important; clip-path: inset(50%)!important; height: 1px!important; margin: 0!important; overflow: hidden!important; padding: 0!important; position: absolute!important; white-space: nowrap!important; width: 1px!important; }';
    document.head.appendChild(style);
    const linkParagraph = document.createElement('p');
    linkParagraph.innerHTML = 'Read the <a href="#docs" target="_blank">docs<span class="visually-hidden-always"><b> opens in a new tab</b></span></a> and the <a href="#guide">guide</a><span class="focus-label" tabindex="0"> (keyboard hint)</span>.';
    root.appendChild(linkParagraph);
    const text = mathTest.getFullText(linkParagraph);
    const ranges = ReedahSentence.buildSentenceRanges(text);
    mathTest.highlightSentence(linkParagraph, ranges[0]);
    const highlighted = mathTest.state.currentHighlightEntries.map(entry => entry.text ?? entry.span.textContent).join('');
    mathTest.clearHighlight();
    const label = linkParagraph.querySelector('.focus-label');
    label.focus();
    if (!label.matches(':focus')) throw Error('Could not focus the test label');
    const focused = mathTest.getFullText(linkParagraph);
    const jobs = ReedahNativeRequestBuilder.buildNarrationJobs(text);
    root.remove();
    style.remove();
    return {results, link:{text, highlighted, focused, spoken:jobs.map(job => job.text).join(' ').trim()}};
  })()`, returnByValue:true});
  await call('Emulation.setFocusEmulationEnabled', {enabled:false});
  assert.ok(!result.exceptionDetails, JSON.stringify(result.exceptionDetails));
  const {results:paragraphs,link} = result.result.value;
  const visibleLinkText = 'Read the docs and the guide.';
  assert.deepEqual(link, {text:visibleLinkText, spoken:visibleLinkText, highlighted:visibleLinkText,
                        focused:'Read the docs and the guide (keyboard hint).'});
  assert.equal(paragraphs.length, 3);
  assert.deepEqual(paragraphs.flatMap(p => p.jobs.map(j => j.text.trim().split(/\s+/)[0])),
    ['It', 'Since', 'Being']);
  for (const paragraph of paragraphs) {
    const spoken = paragraph.jobs.map(j => j.text).join(' ').replace(/\s+/g, ' ').trim();
    assert.equal(spoken, paragraph.visible);
    assert.doesNotMatch(spoken, /<|>|href|https:/);
  }
  assert.match(paragraphs[0].jobs[0].text, /our players\./);
  assert.match(paragraphs[0].jobs[0].text, /A decision.*playtesting event \(FFF-427\),/);
  assert.match(paragraphs[0].jobs[0].text, /FFF-427/);
  console.log('PASS: Factorio sentence starts, inline link text, no HTML leakage, and stable text after highlighting.');
}
