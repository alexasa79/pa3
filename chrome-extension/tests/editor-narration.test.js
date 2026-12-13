const assert = require('node:assert/strict');
const test = require('node:test');
const {EDITABLE_SELECTOR, rootFor, isExcluded, textRuns, focusWords, supportsHighlights} = require('../editor_narration');

test('cursor markers are omitted without shifting offsets into original text nodes', () => {
  const source='\u200d🙂 Read\u200b this\ntext.\ufeff';
  const runs=textRuns(source);
  assert.equal(runs.map(run=>run.text).join(''),'🙂 Read this text.');
  for (const run of runs) assert.equal(source.slice(run.nodeStart,run.nodeStart+run.text.length).replace(/[\r\n]/g,' '),run.text);
  assert.deepEqual(textRuns('\u200d'),[]);
  assert.deepEqual(textRuns(''),[]);
});

test('real emoji and language joiners survive narration', () => {
  for (const text of ['👩‍💻 explains the design.', '👨‍👩‍👧‍👦', 'क्‍ष']) {
    assert.deepEqual(textRuns(text),[{text,nodeStart:0}]);
  }
});

test('phrase focus covers spaces and uses UTF-16 offsets', () => {
  const text='  🙂 Read\u00a0this example. ';
  const words=focusWords(text);
  assert.deepEqual(words,[{start:0,end:5},{start:5,end:10},{start:10,end:15},{start:15,end:24}]);
  assert.equal(words.map(word=>text.slice(word.start,word.end)).join(''),text);
  assert.deepEqual(focusWords('   '),[]);
});

test('an unsupported browser cannot select the DOM-mutating highlighter for an editor', () => {
  assert.equal(supportsHighlights({}),false);
  assert.equal(supportsHighlights({Highlight(){},CSS:{}}),false);
  assert.equal(supportsHighlights({Highlight(){},CSS:{highlights:new Map()}}),true);
});

test('editable DOM determines the range highlight root on any site', () => {
  const style={display:'block',visibility:'visible',opacity:'1'};
  const make = (parent=null, attrs={}) => {
    const el={parentElement:parent,hidden:false,ownerDocument:{location:{hostname:'example.com'},defaultView:{getComputedStyle:()=>style}},
      getAttribute:name=>attrs[name]??null,contains:n=>{for(;n;n=n.parentElement) if(n===el) return true; return false;},
      matches:sel=>sel===EDITABLE_SELECTOR ? ['true','','plaintext-only'].includes(attrs.contenteditable) : attrs.role==='textbox',
      closest:sel=>{for(let n=el;n;n=n.parentElement) if(n.matches(sel) && sel===EDITABLE_SELECTOR) return n; return null;}};
    return el;
  };
  const root=make(null,{contenteditable:''});
  const paragraph=make(root,{contenteditable:'plaintext-only'});
  const card=make(root,{contenteditable:'false'});
  const input=make(card,{contenteditable:'true',role:'textbox'});
  assert.equal(rootFor(make()),null);
  assert.equal(rootFor(paragraph),root);
  assert.equal(rootFor(card),root);
  assert.equal(isExcluded(paragraph,root),false);
  assert.equal(isExcluded(card,root),false);
  assert.equal(isExcluded(input,root),true);
});
