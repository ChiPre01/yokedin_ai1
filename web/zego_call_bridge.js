/*
 * Yoked In — browser calling bridge (ZEGO Web Call Kit).
 *
 * The Flutter app on Android and iOS keeps using the native ZEGO Call Kit,
 * which authenticates with the project AppSign. The Web SDK refuses AppSign and
 * only accepts a token, so this bridge:
 *
 *   1. asks the Cloudflare Worker for a short-lived token for the signed-in
 *      Firebase user (the ServerSecret never reaches the browser);
 *   2. builds the ZEGO "Kit Token" from that token and signs into ZIM, which is
 *      the same invitation channel the phones already use;
 *   3. sends and receives call invitations through ZegoUIKitPrebuilt, so a
 *      browser and a phone can call each other with one identity per user.
 *
 * The call screen is ZEGO's own prebuilt UI, mounted full screen above the
 * Flutter canvas while a call is running.
 *
 * Every method takes and returns JSON text so the Dart side needs no JavaScript
 * object construction. Nothing here stores a credential outside this closure.
 */
(function () {
  'use strict';

  var DEFAULT_TIMEOUT_MS = 20000;

  var state = {
    appId: 0,
    tokenUrl: '',
    instance: null,
    userId: '',
    userName: '',
    inCall: false,
    lastError: '',
  };

  var incomingNotifications = [];

  // ---- Helpers -----------------------------------------------------------

  function reply(value) {
    return JSON.stringify(value);
  }

  function readJson(text, fallback) {
    if (!text) return fallback;
    try {
      var parsed = JSON.parse(text);
      return parsed && typeof parsed === 'object' ? parsed : fallback;
    } catch (error) {
      return fallback;
    }
  }

  function messageFor(error) {
    if (!error) return 'Something went wrong.';
    if (typeof error === 'string') return error;
    if (error.message) return String(error.message);
    if (error.errorMessage) return String(error.errorMessage);
    if (error.errorCode) return 'Call error ' + error.errorCode + '.';
    return 'Something went wrong.';
  }

  function withTimeout(promise, ms, message) {
    return new Promise(function (resolve, reject) {
      var timer = setTimeout(function () {
        reject(new Error(message));
      }, ms);
      promise.then(
        function (value) {
          clearTimeout(timer);
          resolve(value);
        },
        function (error) {
          clearTimeout(timer);
          reject(error);
        }
      );
    });
  }

  function unavailableReason() {
    if (typeof window.ZegoUIKitPrebuilt === 'undefined') {
      return 'The calling library could not be loaded in this browser. Check the connection and reload the page.';
    }
    if (typeof window.ZIM === 'undefined') {
      return 'The call invitation library could not be loaded in this browser. Check the connection and reload the page.';
    }
    return '';
  }

  /**
   * The Call Kit bundle is several megabytes and is fetched from a CDN, so it
   * may still be parsing when the app finishes starting. Waiting for it here
   * turns a "calling could not be loaded" error on a fast first tap into a
   * short wait instead.
   */
  async function ensureSdk(timeoutMs) {
    var deadline = Date.now() + (timeoutMs || 15000);
    while (Date.now() < deadline) {
      if (!unavailableReason()) return true;
      await new Promise(function (resolve) {
        setTimeout(resolve, 200);
      });
    }
    return !unavailableReason();
  }

  function invitationTypes() {
    var kit = window.ZegoUIKitPrebuilt || {};
    return {
      voice:
        typeof kit.InvitationTypeVoiceCall === 'number'
          ? kit.InvitationTypeVoiceCall
          : 0,
      video:
        typeof kit.InvitationTypeVideoCall === 'number'
          ? kit.InvitationTypeVideoCall
          : 1,
    };
  }

  function destroyInstance() {
    var instance = state.instance;
    state.instance = null;
    state.inCall = false;
    if (!instance) return;
    try {
      if (typeof instance.destroy === 'function') instance.destroy();
    } catch (error) {
      /* the instance was already gone */
    }
  }

  // ---- Background call notifications ------------------------------------
  // A browser tab that is in the background is still connected to ZIM, so an
  // invitation arrives and ZEGO's own ring UI opens, but the user cannot see
  // it. This raises a system notification with the caller's name so the
  // invitation is visible outside the tab. A closed tab receives nothing: see
  // docs/WEB_CALLING.md.

  function notificationsSupported() {
    return typeof window.Notification !== 'undefined';
  }

  function showNotification(title, body, tag) {
    if (!notificationsSupported()) return;
    if (window.Notification.permission !== 'granted') return;

    var options = {
      body: body,
      tag: tag,
      requireInteraction: true,
      icon: 'icons/Icon-192.png',
      badge: 'icons/Icon-192.png',
    };

    function attachClick(notification) {
      notification.onclick = function () {
        try {
          window.focus();
        } catch (error) {
          /* some browsers refuse focus() */
        }
        notification.close();
      };
      incomingNotifications.push(notification);
    }

    // Installed PWAs (and iOS) only surface notifications through the service
    // worker registration; a plain Notification constructor is the fallback.
    try {
      if (navigator.serviceWorker && navigator.serviceWorker.ready) {
        navigator.serviceWorker.ready
          .then(function (registration) {
            if (!registration || typeof registration.showNotification !== 'function') {
              return null;
            }
            return registration.showNotification(title, options);
          })
          .catch(function () {
            /* fall through to the constructor below */
            try {
              attachClick(new window.Notification(title, options));
            } catch (error) {
              /* notifications are not available in this browser */
            }
          });
        return;
      }
    } catch (error) {
      /* continue to the constructor */
    }

    try {
      attachClick(new window.Notification(title, options));
    } catch (error) {
      /* notifications are not available in this browser */
    }
  }

  function closeNotifications() {
    for (var index = 0; index < incomingNotifications.length; index += 1) {
      try {
        incomingNotifications[index].close();
      } catch (error) {
        /* already closed */
      }
    }
    incomingNotifications = [];
  }

  document.addEventListener('visibilitychange', function () {
    if (!document.hidden) closeNotifications();
  });

  // ---- Session ----------------------------------------------------------

  async function fetchCallToken(idToken) {
    var response = await fetch(state.tokenUrl, {
      method: 'POST',
      headers: {
        Authorization: 'Bearer ' + idToken,
        'Content-Type': 'application/json',
      },
      body: '{}',
    });

    var body = null;
    try {
      body = await response.json();
    } catch (error) {
      body = null;
    }

    if (!response.ok) {
      var message = body && body.error && body.error.message;
      if (response.status === 503) {
        throw new Error(
          message || 'Browser calling is not configured on the server yet.'
        );
      }
      if (response.status === 401) {
        throw new Error('Please sign in again to make calls.');
      }
      throw new Error(message || 'A call token could not be created.');
    }

    if (!body || typeof body.token !== 'string' || body.token.length === 0) {
      throw new Error('A call token could not be created.');
    }

    return body.token;
  }

  function invitationConfig() {
    return {
      // A phone that has the app closed receives the invitation through ZPNs
      // push, using the same push resource id the native app already uses.
      enableNotifyWhenAppRunningInBackgroundOrQuit: true,
      onIncomingCallReceived: function (callID, caller) {
        var name = (caller && caller.userName) || 'Someone';
        showNotification(
          name + ' is calling',
          'Open Yoked In to answer the call.',
          'yokedin-call-' + callID
        );
      },
      onIncomingCallAcceptButtonPressed: function () {
        state.inCall = true;
        closeNotifications();
      },
      onOutgoingCallAccepted: function () {
        state.inCall = true;
      },
      onIncomingCallDeclineButtonPressed: function () {
        state.inCall = false;
      },
      onOutgoingCallDeclined: function () {
        state.inCall = false;
      },
      onOutgoingCallRejected: function () {
        state.inCall = false;
      },
      onIncomingCallCanceled: function () {
        state.inCall = false;
        closeNotifications();
      },
      onIncomingCallTimeout: function () {
        state.inCall = false;
        closeNotifications();
      },
      onOutgoingCallTimeout: function () {
        state.inCall = false;
      },
    };
  }

  async function signIn(credentialsJson) {
    var credentials = readJson(credentialsJson, {});

    var idToken = typeof credentials.idToken === 'string' ? credentials.idToken : '';
    var userId = typeof credentials.userId === 'string' ? credentials.userId : '';
    var userName =
      typeof credentials.userName === 'string' && credentials.userName
        ? credentials.userName
        : 'User';

    if (!idToken || !userId) {
      return reply({ ok: false, error: 'Please sign in again.' });
    }
    if (!state.tokenUrl || !state.appId) {
      return reply({
        ok: false,
        error: 'Calling is not configured for this build.',
      });
    }

    if (!(await ensureSdk())) {
      return reply({ ok: false, error: unavailableReason() });
    }

    // A new instance means a fresh ZIM login with a fresh token. Reusing the
    // old one would keep an expired credential.
    destroyInstance();

    try {
      var token = await fetchCallToken(idToken);
      var kitToken = window.ZegoUIKitPrebuilt.generateKitTokenForProduction(
        state.appId,
        token,
        null,
        userId,
        userName
      );

      var instance = window.ZegoUIKitPrebuilt.create(kitToken);
      instance.addPlugins({ ZIM: window.ZIM });
      if (typeof instance.setCallInvitationConfig === 'function') {
        instance.setCallInvitationConfig(invitationConfig());
      }

      state.instance = instance;
      state.userId = userId;
      state.userName = userName;
      state.lastError = '';
      return reply({ ok: true });
    } catch (error) {
      state.lastError = messageFor(error);
      return reply({ ok: false, error: state.lastError });
    }
  }

  async function refresh(credentialsJson) {
    if (state.inCall) {
      return reply({ ok: true, skipped: true });
    }
    if (!state.instance) {
      return reply({ ok: false, error: 'No call session to refresh.' });
    }
    return signIn(credentialsJson);
  }

  function signOut() {
    destroyInstance();
    state.userId = '';
    state.userName = '';
    state.lastError = '';
    closeNotifications();
    return reply({ ok: true });
  }

  // ---- Calls ------------------------------------------------------------

  async function startCall(requestJson) {
    var request = readJson(requestJson, {});
    if (!(await ensureSdk())) {
      return reply({ ok: false, error: unavailableReason() });
    }
    if (!state.instance) {
      return reply({ ok: false, error: 'Please wait for calling to connect.' });
    }

    var callees = Array.isArray(request.callees) ? request.callees : [];
    if (callees.length === 0) {
      return reply({ ok: false, error: 'There is nobody to call.' });
    }

    var types = invitationTypes();
    var callType = request.isVideo ? types.video : types.voice;
    var params = {
      callees: callees,
      callType: callType,
      timeout: 60,
      data: typeof request.customData === 'string' ? request.customData : '',
      notificationConfig: {
        // Matches the resourceID the native buttons already send, so a phone
        // that is backgrounded or closed wakes up for a browser call too.
        resourcesID: 'zego_call',
        title: request.title || 'Yoked In call',
        message:
          request.message ||
          (request.isVideo ? 'Video calling...' : 'Audio calling...'),
      },
    };

    if (typeof request.roomId === 'string' && request.roomId) {
      params.roomID = request.roomId;
    }

    try {
      var result = await withTimeout(
        state.instance.sendCallInvitation(params),
        DEFAULT_TIMEOUT_MS,
        'The call invitation timed out. Please try again.'
      );

      var failed = [];
      if (result && Array.isArray(result.errorInvitees)) {
        failed = result.errorInvitees
          .map(function (callee) {
            return callee && (callee.userID || callee.id);
          })
          .filter(Boolean);
      }

      if (failed.length === callees.length) {
        return reply({
          ok: false,
          error:
            'The call invitation could not be delivered. The other person may be offline.',
          failedUserIds: failed,
        });
      }

      return reply({ ok: true, failedUserIds: failed });
    } catch (error) {
      var message = messageFor(error);
      state.lastError = message;
      return reply({ ok: false, error: message });
    }
  }

  async function requestNotifications() {
    if (!notificationsSupported()) return 'unsupported';
    try {
      if (window.Notification.permission === 'granted') return 'granted';
      if (window.Notification.permission === 'denied') return 'denied';
      var result = await window.Notification.requestPermission();
      return result || 'default';
    } catch (error) {
      return 'unsupported';
    }
  }

  // ---- Entry points -----------------------------------------------------

  function initialize(configJson) {
    var config = readJson(configJson, {});
    var appId = Number(config.appId);
    state.appId = Number.isInteger(appId) && appId > 0 ? appId : 0;
    state.tokenUrl =
      typeof config.tokenUrl === 'string' ? config.tokenUrl : '';
    state.lastError = unavailableReason();
    return reply({
      ok: !state.lastError,
      available: !state.lastError,
      error: state.lastError || null,
    });
  }

  function status() {
    var reason = unavailableReason();
    return reply({
      available: !reason,
      signedIn: Boolean(state.instance),
      inCall: state.inCall,
      userId: state.userId,
      error: reason || state.lastError || null,
    });
  }

  window.yokedInCalls = {
    initialize: initialize,
    signIn: signIn,
    refresh: refresh,
    signOut: signOut,
    startCall: startCall,
    requestNotifications: requestNotifications,
    status: status,
  };
})();
