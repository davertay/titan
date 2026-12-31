/** Any JSON value, as returned by `JSON.parse`. */
export type JSONValue = null | boolean | number | string | JSONValue[] | { [key: string]: JSONValue };
