'use strict';
const {ApiError}=require('./pairingService');
const validId=id=>typeof id==='string'&&/^[a-zA-Z0-9_-]{1,128}$/.test(id);
function arrived(destination,fix,now=Date.now()) {
  if(!fix||!Number.isFinite(fix.accuracy)||fix.accuracy<0||fix.accuracy>35||
    !Number.isSafeInteger(fix.timestamp)||fix.timestamp<now-45000||fix.timestamp>now+30000||
    !Number.isFinite(fix.latitude)||Math.abs(fix.latitude)>90||!Number.isFinite(fix.longitude)||Math.abs(fix.longitude)>180) return false;
  const rad=x=>x*Math.PI/180;
  const a=Math.sin(rad(fix.latitude-destination.latitude)/2)**2+
    Math.cos(rad(fix.latitude))*Math.cos(rad(destination.latitude))*Math.sin(rad(fix.longitude-destination.longitude)/2)**2;
  return 6371000*2*Math.asin(Math.sqrt(Math.min(1,a)))<=35;
}
function createDestinationProgress(authorize,firebase,pool,audit) {
  const ref=path=>firebase.database().ref(path);
  const current=uid=>ref(`destination_progress/${uid}`);
  // A cold RTDB transaction first proposes against null even after a get().
  const updateExisting=(reference,update)=>reference.transaction(old=>old==null?null:update(old));
  async function publish(notification) {
    await ref(`destination_notifications/${notification.caregiver_uid}/${notification.id}`).transaction(old=>old||notification);
    await ref(`destination_push_queue/${notification.id}`).transaction(old=>old||{...notification,nextAttemptAt:0});
  }
  async function clearPending(uid,id,navigatorId) {
    await updateExisting(ref(`destination_assignments/${uid}`),old=>
      old?.id===id&&old.navigator_id===navigatorId?null:undefined);
  }
  const terminal=(actor,id)=>ref(`destination_terminal/${actor.uid}/${id}`);
  async function closeDelivery(actor,id,request) {
    const closedAt=Date.now();
    const result=await terminal(actor,id).transaction(old=>{
      const marker=old?.navigator_id===actor.id?old:{navigator_id:actor.id,closedAt};
      if(request&&!marker.unacknowledged) {
        return {...marker,unacknowledged:{
          caregiver_uid:request.caregiver_uid,caregiver_id:request.caregiver_id,
          outcome:'not_arrived',finishedAt:marker.closedAt,
        }};
      }
      return marker===old?undefined:marker;
    });
    await clearPending(actor.uid,id,actor.id);
    return result.snapshot.val();
  }
  async function notifyOutcome(actor,id,saved) {
    let navigator;
    try {navigator=await authorize({id:saved.caregiver_id,uid:saved.caregiver_uid,role:'caregiver'},actor.uid);}
    catch(error) {if(error.status!==403 && error.status!==404) throw error;}
    const activityId=await audit?.({
      actorId:actor.id,navigatorId:actor.id,recipientId:saved.caregiver_id,shared:true,
      action:'destination_outcome',recordId:id,module:'navigation',status:saved.outcome,
      description:saved.outcome==='arrived'?'Arrived at the assigned destination.':'The assigned trip ended before arrival.',
      eventKey:`destination:outcome:${id}`,occurredAt:saved.finishedAt,
    });
    if(!navigator) return false;
    // Stable keys make retries safe after an uncertain network response.
    await publish({id,navigator_uid:actor.uid,caregiver_uid:saved.caregiver_uid,caregiver_id:saved.caregiver_id,
      navigatorName:navigator.name||'Your navigator',status:saved.outcome,createdAt:saved.finishedAt,
      ...(activityId?{activityId}:{})});
    return true;
  }
  async function send(message) {
    let timer;
    try {
      await Promise.race([Promise.resolve().then(()=>firebase.messaging().send(message)),new Promise((_,reject)=>{
        timer=setTimeout(()=>reject(new Error('Push timed out.')),10000);
      })]);
    } finally {clearTimeout(timer);}
  }
  async function finish(actor,id,status) {
    if(actor.role!=='visually_impaired'||!validId(id)) throw new ApiError(403,'navigator_required','Navigator account required.');
    let value=(await current(actor.uid).get()).val();
    if(!value || value.id!==id) {
      // The navigator can cancel as soon as the route is displayed, while
      // acknowledgement is still pending and no progress record exists yet.
      const request=(await ref(`destination_requests/${actor.uid}`).get()).val();
      const accepted=request?.id===id&&request.navigator_id===actor.id&&
        request.navigator_uid===actor.uid&&request.status==='accepted'&&!request.delivered;
      const marker=await closeDelivery(actor,id,accepted?request:undefined);
      if(!marker?.unacknowledged) return value?{accepted:false,closed:true}:{accepted:true};
      // A concurrent acknowledgement may have created progress in the meantime.
      value=(await current(actor.uid).get()).val();
      if(value?.id!==id) {
        if(!marker.outcomeHandled) {
          const delivered=await notifyOutcome(actor,id,marker.unacknowledged);
          await terminal(actor,id).update({outcomeHandled:true,notificationSuppressed:!delivered});
        }
        return {accepted:true};
      }
    }
    if(value.navigator_id!==actor.id) return {accepted:false};
    if(value.notified) {
      await closeDelivery(actor,id);
      return {accepted:true};
    }
    const marker=(await terminal(actor,id).get()).val();
    const earlyOutcome=marker?.navigator_id===actor.id?marker.unacknowledged:undefined;
    if(earlyOutcome) {
      status=earlyOutcome.outcome;
    } else if(status==='not_arrived'&&!value.outcome) {
      const fix=(await ref(`phone_location/${actor.uid}`).get()).val();
      if(fix?.enabled!==false&&fix?.timestamp>=value.createdAt&&arrived(value.destination,fix)) status='arrived';
    }
    await updateExisting(current(actor.uid),old=>old.id===id&&!old.outcome?
      {...old,outcome:status,finishedAt:earlyOutcome?.finishedAt??Date.now()}:undefined);
    const saved=(await current(actor.uid).get()).val();
    if(saved?.id!==id||!saved.outcome) return {accepted:false};
    await closeDelivery(actor,id);
    const delivered=earlyOutcome&&marker.outcomeHandled
      ? !marker.notificationSuppressed
      : await notifyOutcome(actor,id,saved);
    if(earlyOutcome&&!marker.outcomeHandled) {
      await terminal(actor,id).update({outcomeHandled:true,notificationSuppressed:!delivered});
    }
    await updateExisting(current(actor.uid),old=>old.id===id?
      {...old,notified:true,...(!delivered?{notificationSuppressed:true}:{})}:undefined);
    return {accepted:true};
  }
  return {
    recordRequest(request) {
      return audit?.({
        actorId:request.caregiver_id,navigatorId:request.navigator_id,recipientId:request.caregiver_id,
        shared:true,action:'destination_requested',recordId:request.id,module:'navigation',status:'pending',
        description:'Sent a walking destination request to the Navigator.',
        eventKey:`destination:request:${request.id}`,occurredAt:request.createdAt,
      });
    },
    async recordDecision(request,navigator) {
      const activityId=await audit?.({
        actorId:request.navigator_id,navigatorId:request.navigator_id,recipientId:request.caregiver_id,
        shared:true,action:'destination_responded',recordId:request.id,module:'navigation',status:request.status,
        description:request.status==='accepted'?'Accepted a walking destination request.':'Declined a walking destination request.',
        eventKey:`destination:decision:${request.id}`,occurredAt:request.respondedAt,
      });
      await publish({
        id:`response_${request.id}`,navigator_uid:request.navigator_uid,
        caregiver_uid:request.caregiver_uid,caregiver_id:request.caregiver_id,
        navigatorName:navigator.name||'Your navigator',status:request.status,
        destinationName:request.destination.name,createdAt:request.respondedAt,
        ...(activityId?{activityId}:{}),
      });
    },
    async start(assignment) {
      const previous=(await current(assignment.navigator_uid).get()).val();
      if(previous?.id===assignment.id) return;
      if(assignment.respondedAt && previous?.respondedAt>assignment.respondedAt) return;
      if(previous&&!previous.outcome) {
        try {await finish({id:previous.navigator_id,uid:previous.navigator_uid,role:'visually_impaired'},previous.id,'not_arrived');}
        catch(error) {if(error.status!==403&&error.status!==404) throw error;}
      }
      await current(assignment.navigator_uid).transaction(old=>
        old?.id===assignment.id || (assignment.respondedAt && old?.respondedAt>assignment.respondedAt)
          ? undefined : assignment);
      if(assignment.respondedAt) {
        const terminal=(await ref(`destination_terminal/${assignment.navigator_uid}/${assignment.id}`).get()).val();
        if(terminal?.navigator_id===assignment.navigator_id) {
          await finish({id:assignment.navigator_id,uid:assignment.navigator_uid,role:'visually_impaired'},assignment.id,'not_arrived');
        }
      }
    },
    async location(actor,fix) {
      const value=(await current(actor.uid).get()).val();
      if(!value||value.navigator_id!==actor.id) return;
      if(value.outcome) {
        if(!value.notified) await finish(actor,value.id,value.outcome);
        return;
      }
      if(fix.timestamp>=value.createdAt&&arrived(value.destination,fix)) await finish(actor,value.id,'arrived');
    },
    cancel:(actor,id)=>finish(actor,id,'not_arrived'),
    async list(actor) {
      if(actor.role!=='caregiver') throw new ApiError(403,'caregiver_required','Caregiver account required.');
      const values=(await ref(`destination_notifications/${actor.uid}`).get()).val()||{};
      const notifications=[];
      // Recheck consent on every request, once per distinct navigator.
      const access=new Map();
      for(const value of Object.values(values)) {
        if(value.caregiver_id!==actor.id) continue;
        const uid=value.navigator_uid;
        if(!access.has(uid)) {
          try {await authorize(actor,uid);access.set(uid,true);}
          catch(error) {
            if(error.status!==403&&error.status!==404) throw error;
            access.set(uid,false);
          }
        }
        if(!access.get(uid)) continue;
        notifications.push(value);
      }
      return {notifications:notifications.sort((a,b)=>b.createdAt-a.createdAt)};
    },
    async receipt(actor,id,action) {
      if(!validId(id)||!['read','unread','dismiss'].includes(action)) throw new ApiError(400,'invalid_response','Invalid notification response.');
      const {notifications}=await this.list(actor);
      if(!notifications.some(n=>n.id===id)) throw new ApiError(403,'access_revoked','Active navigator consent required.');
      await ref(`destination_notifications/${actor.uid}/${id}`).update(action==='dismiss'?{dismissed:true}:{isRead:action==='read'});
      return {accepted:true};
    },
    async dispatch() {
      const jobs=(await ref('destination_push_queue').orderByChild('nextAttemptAt').endAt(Date.now()).limitToFirst(20).get()).val()||{};
      for(const job of Object.values(jobs)) {
        const queue=ref(`destination_push_queue/${job.id}`);
        if(Date.now()-job.createdAt>86400000) {await queue.remove();continue;}
        try {
          await authorize({id:job.caregiver_id,uid:job.caregiver_uid,role:'caregiver'},job.navigator_uid);
          const tokens=await pool.query('SELECT token,token_hash FROM akay_push_tokens WHERE caregiver_id=$1',[job.caregiver_id]);
          let retry=false;
          for(const token of tokens.rows) {
            if(job.sent?.[token.token_hash]) continue;
            const decision=job.status==='accepted'||job.status==='declined';
            const title=decision?`Destination request ${job.status}`:job.status==='arrived'?'Navigator arrived':'Assigned trip cancelled';
            const body=decision?`${job.navigatorName} ${job.status} the request for ${job.destinationName}.`:
              job.status==='arrived'?'Your navigator reached the assigned destination.':'Navigation to the assigned destination was cancelled before arrival.';
            try {
              await send({token:token.token,notification:{title,body},
                data:{type:'destination_progress',notificationId:job.id},android:{priority:'high'},apns:{payload:{aps:{sound:'default'}}}});
            } catch {
              retry=true;
              continue;
            }
            await queue.child(`sent/${token.token_hash}`).set(true);
          }
          // Retain jobs without tokens so later device registration can receive them.
          if(tokens.rows.length&&!retry) await queue.remove();
          else await queue.update({nextAttemptAt:Date.now()+30000});
        } catch(error) {
          if(error.status===403||error.status===404) await queue.remove();
          else await queue.update({nextAttemptAt:Date.now()+30000});
        }
      }
    },
  };
}
module.exports={createDestinationProgress,arrived};
