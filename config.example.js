// Copy this file to config.js for local development, then add only the
// Supabase project URL and public publishable/anon key. Never add service_role.
window.BAA_CONFIG = Object.freeze({
  supabaseUrl: 'https://YOUR_PROJECT_REF.supabase.co',
  supabaseAnonKey: 'YOUR_PUBLISHABLE_OR_ANON_KEY',
  siteUrl: 'http://localhost:3000',
  bookingGatewayUrl: '', // Public URL of the configured trusted booking proxy
  turnstileSiteKey: '' // Public Turnstile site key, not the secret
});

