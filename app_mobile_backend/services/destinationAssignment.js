'use strict';
const {randomUUID} = require('node:crypto');
const {ApiError} = require('./pairingService');

function createDestinationAssignment(authorize, firebase, progress) {
  const ref = path => firebase.database().ref(path);
  const requests = uid => ref(`destination_requests/${uid}`);
  // RTDB can invoke the first attempt with a cold null cache. A null proposal
  // is a no-op for a missing node and lets the server retry against an existing row.
  const updateExistingRequest = (uid, update) =>
    requests(uid).transaction(current => current == null ? null : update(current));
  const fail = (status, message) => {
    throw new ApiError(status, 'destination_assignment', message);
  };
  function requireNavigator(actor) {
    if (actor.role !== 'visually_impaired') fail(403, 'Navigator account required.');
  }
  const owns = (actor, request) =>
    request?.navigator_id === actor.id && request.navigator_uid === actor.uid;
  const publicRequest = request => request && {
    id: request.id, caregiverName: request.caregiverName, destination: request.destination,
    createdAt: request.createdAt, status: request.status, isRead: request.isRead === true,
    ...(request.activityId ? {activityId: request.activityId} : {}),
  };

  async function authorizedNavigator(request) {
    const navigator = await authorize({
      id: request.caregiver_id, uid: request.caregiver_uid, role: 'caregiver',
    }, request.navigator_uid);
    if (navigator.id !== request.navigator_id) fail(403, 'Navigator account changed.');
    return navigator;
  }

  async function read(actor, stored) {
    requireNavigator(actor);
    const request = stored === undefined ? (await requests(actor.uid).get()).val() : stored;
    if (!owns(actor, request)) return null;
    try {
      await authorizedNavigator(request);
    } catch (error) {
      if (error.status === 403 || error.status === 404) return null;
      throw error;
    }
    // Keep notification history out of the assignment and trip progress payloads.
    const {history, ...latest} = request;
    return logRequest(latest);
  }

  async function logRequest(request) {
    if (request.activityId) return request;
    const activityId = await progress?.recordRequest?.(request);
    if (!activityId) return request;
    await updateExistingRequest(request.navigator_uid, current =>
      current.id === request.id && !current.activityId ? {...current, activityId} : undefined);
    return {...request, activityId};
  }

  async function notifyDecision(request, navigator) {
    if (!request.respondedAt || request.responsePublished) return;
    await progress?.recordDecision(request, navigator);
    await updateExistingRequest(request.navigator_uid, current =>
      current?.id === request.id && !current.responsePublished
        ? {...current, responsePublished: true}
        : undefined);
  }

  async function markDelivered(actor, id) {
    await updateExistingRequest(actor.uid, current =>
      owns(actor, current) && current.id === id && current.status === 'accepted'
        ? {...current, delivered: true}
        : undefined);
  }

  return {
    async send(actor, uid, body) {
      if (actor.role !== 'caregiver' || actor.uid === uid) fail(403, 'Caregiver account required.');
      const navigator = await authorize(actor, uid);
      const d = body.destination;
      if (body.navigator_id !== uid || !d || typeof d.name !== 'string' ||
          !d.name.trim() || d.name.length > 300 || typeof d.address !== 'string' ||
          d.address.length > 1000 || !Number.isFinite(d.latitude) ||
          Math.abs(d.latitude) > 90 || !Number.isFinite(d.longitude) ||
          Math.abs(d.longitude) > 180) fail(400, 'Valid navigator and destination required.');
      const assignment = {
        id: randomUUID(), navigator_id: navigator.id, navigator_uid: uid,
        caregiver_id: actor.id, caregiver_uid: actor.uid,
        caregiverName: actor.name || 'Your caregiver',
        createdAt: Date.now(), status: 'pending',
        destination: {name: d.name, address: d.address, latitude: d.latitude, longitude: d.longitude},
      };
      const previous = (await requests(uid).get()).val();
      let previousAuthorized = false;
      if (previous?.navigator_id === navigator.id) {
        try {
          await authorizedNavigator(previous);
          previousAuthorized = true;
        } catch (error) {
          if (error.status !== 403 && error.status !== 404) throw error;
        }
        if (previousAuthorized) await notifyDecision(previous, navigator);
      }
      const result = await requests(uid).transaction(current => {
        if (current && current.id !== previous?.id) return;
        if (previousAuthorized && current?.status === 'accepted' && !current.delivered) return;
        if (previousAuthorized && current?.respondedAt && !current.responsePublished) return;
        if (!current || current.navigator_id !== navigator.id || current.navigator_uid !== uid) return assignment;
        // Archive atomically with replacement, including concurrent read receipts.
        const history = {...current.history};
        if (!current.dismissed) {
          history[current.id] = {
            ...publicRequest(current), caregiver_id: current.caregiver_id, caregiver_uid: current.caregiver_uid,
            destination: {name: current.destination.name, address: current.destination.address},
            status: current.status === 'pending' ? 'replaced' : current.status,
          };
        }
        return {...assignment, history};
      });
      if (!result.committed) fail(409, 'A destination changed or is still being opened. Try again shortly.');
      return {assignment: await logRequest(assignment)};
    },

    async current(actor) {
      requireNavigator(actor);
      const stored = (await requests(actor.uid).get()).val();
      const request = await read(actor, stored);
      if (request?.respondedAt && !request.responsePublished) {
        await notifyDecision(request, actor);
      }
      const history = [];
      const allowed = new Map();
      if (owns(actor, stored)) {
        for (const item of Object.values(stored.history || {})) {
          if (!allowed.has(item.caregiver_id)) {
            try {
              await authorizedNavigator({...item, navigator_id: actor.id, navigator_uid: actor.uid});
              allowed.set(item.caregiver_id, true);
            } catch (error) {
              if (error.status !== 403 && error.status !== 404) throw error;
              allowed.set(item.caregiver_id, false);
            }
          }
          if (allowed.get(item.caregiver_id)) history.push(publicRequest(item));
        }
      }
      return {request: request?.dismissed ? null : publicRequest(request),
        history: history.sort((a,b) => b.createdAt - a.createdAt)};
    },

    async receipts(actor, ids, action) {
      requireNavigator(actor);
      if (!Array.isArray(ids) || !ids.length || !['read', 'unread', 'dismiss'].includes(action)) {
        fail(400, 'Invalid notification response.');
      }
      const feed = await this.current(actor);
      const visible = new Set(feed.history.map(item => item.id));
      if (feed.request) visible.add(feed.request.id);
      if (!ids.every(id => visible.has(id))) fail(404, 'Notification unavailable.');
      // Only apply the IDs shown when the user confirmed the action.
      const result = await updateExistingRequest(actor.uid, current => {
        if (!owns(actor, current)) return;
        const history = {...current.history};
        const next = {...current, history};
        for (const id of ids) {
          if (current.id === id) {
            if (action === 'dismiss') next.dismissed = true;
            else next.isRead = action === 'read';
          } else if (history[id]?.id !== id) return;
          else if (action === 'dismiss') delete history[id];
          else history[id] = {...history[id], isRead: action === 'read'};
        }
        return next;
      });
      if (!result.committed) fail(409, 'Notification changed.');
      return this.current(actor);
    },

    async respond(actor, id, action) {
      requireNavigator(actor);
      if (['read', 'unread', 'dismiss'].includes(action)) {
        return this.receipts(actor, [id], action);
      }
      if (!['accept', 'decline'].includes(action)) fail(400, 'Invalid request response.');
      const request = await read(actor);
      if (!request || request.dismissed || request.id !== id) fail(404, 'This destination request is no longer available.');
      const status = action === 'accept' ? 'accepted' : 'declined';
      const respondedAt = Date.now();
      const result = await updateExistingRequest(actor.uid, current => {
        if (!owns(actor, current) || current.id !== id) return;
        if (current.dismissed) return;
        if (current.status === status) return current;
        if (current.status !== 'pending') return;
        return {...current, status, respondedAt, isRead: true};
      });
      const saved = result.snapshot.val();
      if (!result.committed || !owns(actor, saved) || saved.id !== id) {
        fail(409, 'This destination request has already changed.');
      }
      await notifyDecision(saved, actor);
      return this.current(actor);
    },

    async pending(actor) {
      const request = await read(actor);
      if (request?.status !== 'accepted' || request.delivered) return {assignment: null};
      const terminal = (await ref(`destination_terminal/${actor.uid}/${request.id}`).get()).val();
      if (terminal?.navigator_id === actor.id) {
        await markDelivered(actor, request.id);
        return {assignment: null};
      }
      await notifyDecision(request, actor);
      return {assignment: {id: request.id, destination: request.destination, status: request.status}};
    },

    async acknowledge(actor, id) {
      requireNavigator(actor);
      const request = await read(actor);
      if (!request || request.id !== id || request.status !== 'accepted' || request.delivered) return {ok: true};
      const terminal = (await ref(`destination_terminal/${actor.uid}/${id}`).get()).val();
      if (terminal?.navigator_id !== actor.id) await progress?.start({...request, createdAt: Date.now()});
      await markDelivered(actor, id);
      return {ok: true};
    },
  };
}
module.exports = {createDestinationAssignment};
