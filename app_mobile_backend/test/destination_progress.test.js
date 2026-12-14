'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {createDestinationProgress,arrived}=require('../services/destinationProgress');
const {createDestinationAssignment}=require('../services/destinationAssignment');
const navigator={id:'nav-db',uid:'nav-uid',role:'visually_impaired'};
const caregiver={id:'carer-db',uid:'carer-uid',role:'caregiver'};
const destination={latitude:10,longitude:20};
const fix=()=>({...destination,accuracy:5,timestamp:Date.now()});
function setup(audit) {
  const data={};const sends=[];let allowed=true,failPush=false;
  const at=path=>path.split('/').reduce((v,k)=>v?.[k],data);
  const put=(path,value)=>{const parts=path.split('/');let node=data;for(const key of parts.slice(0,-1)) node=node[key]??={};if(value===null) delete node[parts.at(-1)];else node[parts.at(-1)]=value;};
  const ref=path=>({get:async()=>({val:()=>at(path)??null}),set:async v=>put(path,v),
    transaction:async fn=>{
      const v=fn(at(path));
      if(v!==undefined) put(path,v);
      return {committed:v!==undefined,snapshot:{val:()=>at(path)??null}};
    },
    update:async v=>put(path,{...at(path),...v}),remove:async()=>put(path,null),child:key=>ref(`${path}/${key}`),
    orderByChild:()=>ref(path),limitToLast:()=>ref(path),limitToFirst:()=>ref(path),endAt:()=>ref(path)});
  const authorize=async(actor,uid)=>{
    if(!allowed||actor.id!==caregiver.id||uid!==navigator.uid) throw Object.assign(new Error('Revoked'),{status:403});
    return {id:navigator.id,name:'Test navigator'};
  };
  const tokens=[{token:'test-token',token_hash:'hash'}];
  const firebase={database:()=>({ref}),messaging:()=>({send:async message=>{if(failPush||message.token==='broken') throw new Error('Offline');sends.push(message);}})};
  const service=createDestinationProgress(authorize,firebase,{query:async()=>({rows:tokens})},audit);
  const assignment={id:'assignment-1',navigator_id:navigator.id,navigator_uid:navigator.uid,
    caregiver_id:caregiver.id,caregiver_uid:caregiver.uid,createdAt:Date.now()-1000,destination};
  return {service,data,sends,tokens,assignment,reopen:()=>createDestinationAssignment(authorize,firebase,service),revoke:()=>{allowed=false;},failPush:value=>{failPush=value;}};
}
test('a failing device cannot block or duplicate the cancellation on another device',async()=>{
  const c=setup();
  c.tokens.unshift({token:'broken',token_hash:'other'});
  await c.service.start(c.assignment);
  await c.service.cancel(navigator,c.assignment.id);
  await c.service.dispatch();
  assert.equal(c.sends[0].notification.title,'Assigned trip cancelled');
  c.tokens[0].token='recovered';
  await c.service.dispatch();
  assert.deepEqual(c.sends.map(message=>message.token),['test-token','recovered']);
});
test('arrival requires a fresh accurate fix near the destination',()=>{
  assert.equal(arrived(destination,fix()),true);
  for(const change of [{accuracy:100},{accuracy:null},{timestamp:Date.now()-60000},{latitude:11},{latitude:NaN}])
    assert.equal(arrived(destination,{...fix(),...change}),false);
});
test('assigned arrival is durable, delivered once, and cancellation cannot replace arrival',async()=>{
  const c=setup();await c.service.start(c.assignment);
  await c.service.location(navigator,{...fix(),latitude:11});
  assert.equal((await c.service.list(caregiver)).notifications.length,0);
  await c.service.location(navigator,fix());
  await c.service.location(navigator,fix());
  assert.equal((await c.service.list(caregiver)).notifications[0].status,'arrived');
  await c.service.dispatch();
  await c.service.location(navigator,fix());
  assert.equal(c.sends.length,1);
  assert.equal(c.sends[0].data.type,'destination_progress');
  await c.service.cancel(navigator,c.assignment.id);
  assert.equal((await c.service.list(caregiver)).notifications[0].status,'arrived');
  await c.service.dispatch();assert.equal(c.sends.length,1);
});
test('cancel before arrival reports not arrived; receipts and revocation are enforced',async()=>{
  const c=setup();await c.service.start(c.assignment);
  await c.service.cancel(navigator,c.assignment.id);
  assert.equal((await c.service.list(caregiver)).notifications[0].status,'not_arrived');
  await c.service.receipt(caregiver,c.assignment.id,'read');
  assert.equal((await c.service.list(caregiver)).notifications[0].isRead,true);
  c.revoke();assert.equal((await c.service.list(caregiver)).notifications.length,0);
  await c.service.dispatch();assert.equal(c.sends.length,0);
  await assert.rejects(c.service.receipt(caregiver,c.assignment.id,'dismiss'));
});
test('the oldest read notification remains accessible beyond 100 items',async()=>{
  const c=setup();
  const rows={};
  for(let i=0;i<105;i++) {
    rows[i]={id:String(i),caregiver_id:caregiver.id,navigator_uid:navigator.uid,createdAt:i,isRead:true};
  }
  c.data.destination_notifications={[caregiver.uid]:rows};
  const feed=await c.service.list(caregiver);
  assert.equal(feed.notifications.length,105);
  assert.equal(feed.notifications.at(-1).id,'0');
  await c.service.receipt(caregiver,'0','dismiss');
  assert.equal(rows[0].dismissed,true);
  assert.equal(rows[1].dismissed,undefined);
});
test('wrong account cannot cancel and push failures leave a retry job',async()=>{
  const c=setup();await c.service.start(c.assignment);
  assert.equal((await c.service.cancel({...navigator,id:'other'},c.assignment.id)).accepted,false);
  await assert.rejects(c.service.cancel(caregiver,c.assignment.id));
  await c.service.location(navigator,fix());c.failPush(true);await c.service.dispatch();
  assert.ok(c.data.destination_push_queue[c.assignment.id]);
  c.failPush(false);await c.service.dispatch();assert.equal(c.sends.length,1);
});
test('replacement reports the old unfinished journey and cannot cancel the new assignment by old ID',async()=>{
  const c=setup();await c.service.start(c.assignment);
  await c.service.start({...c.assignment,id:'assignment-2'});
  assert.equal((await c.service.list(caregiver)).notifications[0].status,'not_arrived');
  assert.equal((await c.service.cancel(navigator,c.assignment.id)).accepted,false);
  await c.service.location(navigator,fix());
  assert.equal((await c.service.list(caregiver)).notifications.length,2);
});
test('a recent confirmed position wins over a cancellation request',async()=>{
  const c=setup();await c.service.start(c.assignment);
  c.data.phone_location={[navigator.uid]:{...fix(),enabled:true}};
  await c.service.cancel(navigator,c.assignment.id);
  assert.equal((await c.service.list(caregiver)).notifications[0].status,'arrived');
});

test('cancel before acknowledgement notifies the caregiver once and does not restart delivery',async()=>{
  const c=setup();
  const {assignment}=await c.reopen().send(caregiver,navigator.uid,{navigator_id:navigator.uid,destination:{...destination,name:'Test destination',address:''}});
  await c.reopen().respond(navigator,assignment.id,'accept');
  assert.equal((await c.reopen().pending(navigator)).assignment.id,assignment.id);
  await c.service.cancel(navigator,assignment.id);
  assert.equal(c.data.destination_assignments?.[navigator.uid],undefined);
  assert.equal((await c.reopen().pending(navigator)).assignment,null);
  assert.equal(c.data.destination_progress,undefined);
  const notifications=(await c.service.list(caregiver)).notifications;
  assert.equal(notifications.length,2);
  assert.equal(notifications.find(item=>item.id===assignment.id).status,'not_arrived');
  await c.service.dispatch();
  const cancellation=c.sends.find(item=>item.data.notificationId===assignment.id);
  assert.match(cancellation.notification.body,/cancelled before arrival/);
  // Also repair an older leftover delivery when a cancellation is retried.
  c.data.destination_assignments={};
  c.data.destination_assignments[navigator.uid]=assignment;
  await c.service.cancel(navigator,assignment.id);
  await c.reopen().acknowledge(navigator,assignment.id);
  await c.service.dispatch();
  assert.equal(c.sends.filter(item=>item.data.notificationId===assignment.id).length,1);
  assert.equal(c.data.destination_assignments[navigator.uid],undefined);
  assert.equal((await c.reopen().pending(navigator)).assignment,null);
});

test('a cancellation retry keeps the accepted request outcome after a replacement',async()=>{
  let failAudit=true;
  const c=setup(async event=>{
    if(failAudit&&event.action==='destination_outcome') throw new Error('Audit unavailable');
  });
  const requests=c.reopen();
  const body={navigator_id:navigator.uid,destination:{...destination,name:'Test destination',address:''}};
  const {assignment}=await requests.send(caregiver,navigator.uid,body);
  await requests.respond(navigator,assignment.id,'accept');
  await assert.rejects(c.service.cancel(navigator,assignment.id),/Audit unavailable/);
  assert.equal((await requests.pending(navigator)).assignment,null);
  const {assignment:replacement}=await requests.send(caregiver,navigator.uid,body);
  await requests.respond(navigator,replacement.id,'accept');
  await requests.acknowledge(navigator,replacement.id);
  failAudit=false;
  await c.service.cancel(navigator,assignment.id);
  const notifications=(await c.service.list(caregiver)).notifications;
  assert.equal(notifications.find(item=>item.id===assignment.id).status,'not_arrived');
  assert.equal(c.data.destination_progress[navigator.uid].id,replacement.id);
  assert.equal(c.data.destination_progress[navigator.uid].outcome,undefined);
});

test('finishing an old journey never deletes a newer pending delivery',async()=>{
  const c=setup();await c.service.start(c.assignment);
  const next={...c.assignment,id:'assignment-2'};
  c.data.destination_assignments={[navigator.uid]:next};
  await c.service.cancel(navigator,c.assignment.id);
  assert.equal(c.data.destination_assignments[navigator.uid].id,next.id);
});
test('request decisions and trip outcomes reach the sending caregiver as separate notifications',async()=>{
  const events=new Map();
  const c=setup(async event=>{
    events.set(event.eventKey,event);
    return event.eventKey;
  });
  const requests=c.reopen();
  const {assignment}=await requests.send(caregiver,navigator.uid,{navigator_id:navigator.uid,destination:{...destination,name:'Health center',address:''}});
  assert.equal((await requests.current(navigator)).request.activityId, `destination:request:${assignment.id}`);
  assert.equal(events.get(`destination:request:${assignment.id}`).actorId,caregiver.id);
  await c.service.location(navigator,fix());
  assert.equal((await c.service.list(caregiver)).notifications.length,0);
  await requests.respond(navigator,assignment.id,'accept');
  await requests.respond(navigator,assignment.id,'accept');
  assert.deepEqual((await c.service.list(caregiver)).notifications.map(item=>item.status),['accepted']);
  await c.service.dispatch();
  assert.equal(c.sends.length,1);
  assert.equal(c.sends[0].notification.title,'Destination request accepted');
  await requests.acknowledge(navigator,assignment.id);
  await c.service.location(navigator,fix());
  const notifications=(await c.service.list(caregiver)).notifications;
  assert.deepEqual(notifications.map(item=>item.status).sort(),['accepted','arrived']);
  assert.equal(new Set(notifications.map(item=>item.id)).size,2);
  const response=notifications.find(item=>item.status==='accepted');
  assert.equal(response.activityId,`destination:decision:${assignment.id}`);
  assert.equal(events.get(response.activityId).recipientId,caregiver.id);
  assert.equal(events.get(response.activityId).status,'accepted');
  const arrival=notifications.find(item=>item.status==='arrived');
  assert.equal(arrival.activityId,`destination:outcome:${assignment.id}`);
  assert.equal(events.get(arrival.activityId).status,'arrived');
  assert.equal(events.size,3);
  await c.service.receipt(caregiver,response.id,'read');
  await c.service.receipt(caregiver,response.id,'unread');
  assert.equal((await c.service.list(caregiver)).notifications.find(item=>item.id===response.id).isRead,false);
});
test('orphaned pending delivery can be cancelled without progress metadata and cannot return after reopening',async()=>{
  const c=setup();
  c.data.destination_assignments={[navigator.uid]:c.assignment};
  assert.equal((await c.service.cancel(navigator,c.assignment.id)).accepted,true);
  assert.equal(c.data.destination_assignments[navigator.uid],undefined);
  // Simulate a late stale write after cancellation and process restart.
  c.data.destination_assignments[navigator.uid]=c.assignment;
  assert.equal((await c.reopen().pending(navigator)).assignment,null);
  assert.equal(c.sends.length,0);
});
test('a navigator can stop their own assignment after caregiver consent is revoked without notifying that caregiver',async()=>{
  const c=setup();await c.service.start(c.assignment);
  c.data.destination_assignments={[navigator.uid]:c.assignment};
  c.revoke();
  assert.equal((await c.service.cancel(navigator,c.assignment.id)).accepted,true);
  assert.equal(c.data.destination_assignments[navigator.uid],undefined);
  assert.equal(c.data.destination_notifications,undefined);
  assert.equal(c.sends.length,0);
  c.data.destination_assignments[navigator.uid]=c.assignment;
  assert.equal((await c.reopen().pending(navigator)).assignment,null);
});
