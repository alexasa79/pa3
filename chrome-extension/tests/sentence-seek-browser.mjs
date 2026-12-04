import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';

export async function checkSentenceSeeking(call) {
  const manifest=JSON.parse(await readFile(new URL('../manifest.json',import.meta.url),'utf8'));
  const scripts=await Promise.all(manifest.content_scripts[0].js.map(file=>readFile(new URL('../'+file,import.meta.url),'utf8')));
  await call('Page.navigate',{url:'about:blank'});
  await call('Runtime.evaluate',{expression:`document.body.innerHTML='<main><p id="spoken">First sentence here. Second sentence here. Third sentence here.</p></main>';`});
  const css=await readFile(new URL('../content.css',import.meta.url),'utf8');
  await call('Runtime.evaluate',{expression:`document.head.appendChild(document.createElement('style')).textContent=${JSON.stringify(css)};`});
  const content=scripts.pop().replace(/\}\)\(\);\s*$/,`globalThis.seekTest={enable,disable,handleSessionMessage,state};})();`);
  const loaded=await call('Runtime.evaluate',{expression:`globalThis.requests=[];globalThis.savedRates=[];
    globalThis.chrome={storage:{onChanged:{addListener(listener){globalThis.onStorageChanged=listener}},
    local:{set(items,done){savedRates.push(items.pa3Rate);done()}}},runtime:{onMessage:{addListener(){}},sendMessage(){},
    connect(){return {onMessage:{addListener(){}},onDisconnect:{addListener(){}},postMessage(m){requests.push(m)},disconnect(){}}}}};`
    +scripts.join('\n')+'\n'+content});
  assert.ok(!loaded.exceptionDetails,JSON.stringify(loaded.exceptionDetails));
  const result=await call('Runtime.evaluate',{expression:`(async()=>{
    const api=seekTest, ctx={currentTime:0,destination:{},resume:async()=>{},
      createBuffer(){return {copyToChannel(){}}},createBufferSource(){return {playbackRate:{},connect(){},disconnect(){},start(){},stop(){}}}};
    const Stream=ReedahStreamAudio.StreamAudio;
    ReedahStreamAudio.StreamAudio=class extends Stream{constructor(options){super({...options,getContext:()=>ctx})}};
    ReedahStreamAudio.unlock=async()=>{};
    api.enable();const el=document.querySelector('#spoken');api.state.overlays.get(el).click();
    const session=api.state.activeSession,targets=session.navigationTargets;
    const pcm=btoa(String.fromCharCode(...new Uint8Array(24000*4)));
    const append=(piece,index,time)=>api.handleSessionMessage(session,{type:'audio',stream:true,index:0,pieceIndex:piece,
      sampleRate:24000,samples:24000,audioBase64:pcm,location:0,length:session.sourceText.length,rate:1,
      wordTimings:[{location:targets[index].start,length:5,start:time,end:time+.2}]});
    const next=()=>api.state.controls.skipSentence.click(),prev=()=>api.state.controls.prevSentence.click();
    append(0,0,0);await Promise.resolve();
    const first=api.state.currentAudio;
    const initial={count:targets.length,previousEnabled:!api.state.controls.prevSentence.disabled,
      nextTitle:api.state.controls.skipSentence.title,previousTitle:api.state.controls.prevSentence.title};
    next();const pending=api.state.controls.sentence.textContent;
    next();prev();append(1,1,1.1);await Promise.resolve();
    const resumed={sameStream:api.state.currentAudio===first,offset:first.offset,status:api.state.controls.sentence.textContent};
    api.state.controls.playPause.click();prev();await Promise.resolve();
    const rewound={paused:api.state.isPaused,offset:first.offset};
    next();await Promise.resolve();append(2,2,2.1);
    api.handleSessionMessage(session,{type:'audio_end',index:0,chunks:3});
    ctx.currentTime=1.2;
    await new Promise(resolve=>requestAnimationFrame(resolve));
    const clockStatus=api.state.controls.sentence.textContent;
    // All three sentences have timings now. The focus must still contain only
    // the word from the sentence selected by the audio clock.
    const focus=first.focusRange;
    const expectedFocus={start:targets[2].start,end:targets[2].start+5};
    prev();await Promise.resolve();const previousOffset=first.offset;
    const starts=requests.filter(m=>m.type==='start'),consumed=requests.filter(m=>m.type==='consumed');
    const [slower, resetSpeed, faster]=api.state.controls.speedButtons;
    const toolbar=api.state.controls.el.getBoundingClientRect();
    const navigation=api.state.controls.playPause.getBoundingClientRect();
    const speedRects=[slower,resetSpeed,faster].map(button=>button.getBoundingClientRect());
    const layout={
      belowNavigation:speedRects.every(rect=>rect.top>=navigation.bottom),
      sameRow:speedRects.every(rect=>rect.top===speedRects[0].top),
      aboveBottomEdge:innerHeight-toolbar.bottom>=40,
      inViewport:toolbar.top>=0 && toolbar.left>=0 && toolbar.right<=innerWidth
    };
    faster.click();
    const speedBefore={pending:resetSpeed.textContent, active:first.currentRate};
    ctx.currentTime+=1.1;
    await new Promise(resolve=>requestAnimationFrame(resolve));
    const speedAfter={label:resetSpeed.textContent, active:first.currentRate, focus:first.focusRange};
    onStorageChanged({pa3Rate:{newValue:1.35}}, 'local');
    const optionsSpeed={label:resetSpeed.textContent,active:first.currentRate};
    prev();await Promise.resolve();
    const appliedOptionsRate=first.currentRate;
    resetSpeed.click();
    prev();await Promise.resolve();
    const resetRate=first.currentRate;
    slower.click();
    api.disable();
    return {layout,speedBefore,speedAfter,optionsSpeed,appliedOptionsRate,resetRate,savedRates,initial,pending,resumed,rewound,clockStatus,focus,expectedFocus,previousOffset,startCount:starts.length,
      passageCount:starts[0].sentenceRanges.length,consumed:consumed.length,disposed:first.disposed};
  })()`,returnByValue:true,awaitPromise:true});
  assert.ok(!result.exceptionDetails,JSON.stringify(result.exceptionDetails));
  const data=result.result.value;
  assert.deepEqual(data.initial,{count:3,previousEnabled:true,nextTitle:'Next sentence',previousTitle:'Previous sentence'});
  assert.match(data.pending,/Buffering.*S 2\/3/);
  assert.equal(data.resumed.sameStream,true);assert.equal(data.resumed.offset,1.1);assert.match(data.resumed.status,/S 2\/3/);
  assert.deepEqual(data.rewound,{paused:false,offset:0});
  assert.match(data.clockStatus,/S 3\/3/);assert.equal(data.previousOffset,1.1);
  assert.deepEqual(data.focus,data.expectedFocus,'Streaming playback focus stays inside the current sentence');
  assert.deepEqual(data.layout,{belowNavigation:true,sameRow:true,aboveBottomEdge:true,inViewport:true});
  assert.deepEqual(data.speedBefore,{pending:'1.1×…',active:1});
  assert.deepEqual(data.speedAfter,{label:'1.1×',active:1.1,focus:data.expectedFocus});
  assert.deepEqual(data.optionsSpeed,{label:'1.35×…',active:1.1});
  assert.equal(data.appliedOptionsRate,1.35);
  assert.equal(data.resetRate,1);
  assert.deepEqual(data.savedRates,[1.1,1,0.9]);
  assert.equal(data.startCount,1);assert.equal(data.passageCount,1);assert.equal(data.consumed,0);assert.equal(data.disposed,true);
  console.log('PASS: actual sentence and speed controls, buffering/rapid clicks, pause-and-seek, audio-clock sentence counts and no paragraph regeneration.');
  const crossing=await call('Runtime.evaluate',{expression:`(async()=>{
    document.body.innerHTML='<main><p id="oldest">Oldest sentence here.</p><p id="previous">First sentence here. Last sentence here.</p><p id="current">Current sentence here. Following sentence here.</p></main>';
    requests.length=0;
    const api=seekTest;api.enable();
    api.state.overlays.get(document.querySelector('#current')).click();
    const enabledBeforeAudio=!api.state.controls.prevSentence.disabled;
    const current=api.state.activeSession;
    const pcm=btoa(String.fromCharCode(...new Uint8Array(24000*4)));
    const append=(session)=>api.handleSessionMessage(session,{type:'audio',stream:true,index:0,pieceIndex:0,
      sampleRate:24000,samples:24000,audioBase64:pcm,location:0,length:session.sourceText.length,rate:1,
      wordTimings:session.navigationTargets.map((target,index)=>({location:target.start,length:5,start:index*.4,end:index*.4+.2}))});
    append(current);await Promise.resolve();
    api.state.controls.playPause.click();
    api.state.controls.prevSentence.click();await Promise.resolve();
    const destination=api.state.activeEl.id;
    const previous=api.state.activeSession;
    append(previous);await Promise.resolve();
    const offset=api.state.currentAudio?.offset;
    const status=api.state.controls.sentence.textContent;
    const resumed=!api.state.isPaused;
    api.state.controls.prevSentence.click();await Promise.resolve();
    const withinParagraph={destination:api.state.activeEl.id,offset:api.state.currentAudio?.offset};
    api.state.controls.prevSentence.click();await Promise.resolve();
    const oldest=api.state.activeSession;
    append(oldest);await Promise.resolve();
    api.state.controls.prevSentence.click();await Promise.resolve();
    const atBeginning={destination:api.state.activeEl.id,offset:api.state.currentAudio?.offset};
    api.disable();return {destination,offset,status,enabledBeforeAudio,resumed,withinParagraph,atBeginning};
  })()`,returnByValue:true,awaitPromise:true});
  assert.ok(!crossing.exceptionDetails,JSON.stringify(crossing.exceptionDetails));
  assert.equal(crossing.result.value.destination,'previous','Previous sentence must cross to the preceding DOM paragraph');
  assert.equal(crossing.result.value.offset,.4,'Crossing backward starts at the previous paragraph’s final sentence');
  assert.match(crossing.result.value.status,/S 2\/2/);
  assert.equal(crossing.result.value.enabledBeforeAudio,true,'Previous remains available while the first sentence is buffering');
  assert.equal(crossing.result.value.resumed,true,'Crossing backward resumes paused playback');
  assert.deepEqual(crossing.result.value.withinParagraph,{destination:'previous',offset:0});
  assert.deepEqual(crossing.result.value.atBeginning,{destination:'oldest',offset:0});
  console.log('PASS: previous sentence crosses DOM paragraph boundaries to the final sentence.');
}
