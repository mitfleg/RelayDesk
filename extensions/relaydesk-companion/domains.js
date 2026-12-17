// Both the popup and the MV3 worker must apply the same host boundaries.
const SiteList = (() => {
  const defaults = ["claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com",
                    "claude.app", "claudemcpcontent.com", "clau.de"];
  function normalize(value) {
    if (typeof value !== "string") return "";
    const text = value.trim().toLowerCase().replace(/\.$/, "");
    if (!text || /[\s/:@?#%*\\[\]]/u.test(text)) return "";
    try {
      const host = new URL("https://" + text).hostname;
      const labels = host.split(".");
      if (host.length > 253 || labels.length < 2 || /^\d+$/.test(labels.at(-1))) return "";
      if (labels.some(part => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(part))) return "";
      return host;
    } catch { return ""; }
  }
  function unique(values) {
    return Array.isArray(values) ? [...new Set(values.map(normalize).filter(Boolean))] : [];
  }
  function matching(host, domains) {
    const name = normalize(host);
    return domains.find(domain => name === domain || name.endsWith("." + domain));
  }
  return { defaults, normalize, unique, matching };
})();
