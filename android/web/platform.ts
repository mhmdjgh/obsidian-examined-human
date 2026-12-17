// The app shell this page runs in, fixed at build time: web-build.mjs (Android) and ios/web-build.mjs
// define __EH_PLATFORM__. Tests import the sources directly and run as Android.
declare const __EH_PLATFORM__: string | undefined;

export const IOS = typeof __EH_PLATFORM__ !== 'undefined' && __EH_PLATFORM__ === 'ios';

/** Wording that names the phone's own features. Everything else is shared. */
export const WORDS = IOS ? {
  lockOff: 'Off · Use Face ID or your passcode',
  lockOffLong: 'Off · Tap to require Face ID or your passcode',
  lockOnLong: 'On · Locks the app and covers it in the app switcher',
  secureName: 'Hide from screen recording',
  secureOnShort: 'On · Tap to stop hiding',
  secureOn: 'On · Covered while the screen is recorded or mirrored, and in the app switcher',
  secureOff: 'Off · iOS does not let apps block screenshots',
  secureToastOn: 'Hidden from screen recording',
  secureToastOff: 'Shown in screen recordings',
  chooseFolder: 'Choose the folder containing your EH .db file, in On My iPhone or iCloud Drive, or choose an empty folder to start fresh.',
  notificationsBlocked: 'Notifications are off for Examined Human. Turn them on in the Settings app → Notifications → Examined Human.',
  nudgeTiming: 'iOS shows each nudge at its time. The app plans it from your streaks when it last ran, so a day you validated on another device may still get one.',
  keyStorage: 'The key is kept in this iPhone’s keychain and sent only to that provider’s address.',
} : {
  lockOff: 'Off · Use your phone’s screen lock',
  lockOffLong: 'Off · Tap to require your phone’s screen lock',
  lockOnLong: 'On · Locks the app and its recent-apps preview',
  secureName: 'Block screenshots',
  secureOnShort: 'On · Tap to allow screenshots',
  secureOn: 'On · Screenshots and the recent-apps preview are blocked',
  secureOff: 'Off · Screenshots are allowed',
  secureToastOn: 'Screenshots blocked',
  secureToastOff: 'Screenshots allowed',
  chooseFolder: 'Choose the local folder containing your EH .db file, or choose an empty folder to start fresh.',
  notificationsBlocked: 'Android notifications are blocked for Examined Human. Allow them in Android Settings → Apps → Examined Human → Notifications.',
  nudgeTiming: '',
  keyStorage: 'The key is encrypted by Android, kept on this phone and sent only to that provider’s address.',
};
