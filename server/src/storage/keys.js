// Keys we generate look like "users/<uuid>/<uuid>". Anything else is refused outright,
// by every storage provider, before any disk or network access.
const KEY_FORMAT = /^[A-Za-z0-9_-]+(\/[A-Za-z0-9_-]+)*$/;

/** Throws unless `key` has the shape of a key we generate. Returns it for chaining. */
export function assertValidKey(key) {
  if (typeof key !== 'string' || !KEY_FORMAT.test(key)) {
    throw new Error(`Invalid storage key: ${key}`);
  }
  return key;
}
