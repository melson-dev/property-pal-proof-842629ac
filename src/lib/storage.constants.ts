// Gate 2B — client-safe constants. NO secrets, NO service-role import.
export const TEMP_BUCKET = 'temp-uploads' as const;

export const TEMP_MIME_ALLOW = [
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/heic',
  'image/heif',
  'application/pdf',
] as const;

export const MIME_EXT: Record<(typeof TEMP_MIME_ALLOW)[number], string> = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/heic': 'heic',
  'image/heif': 'heif',
  'application/pdf': 'pdf',
};

export const TEMP_MAX_BYTES = 25 * 1024 * 1024;
export const TEMP_KEY_PREFIX = 'workspace/';
export const INTENT_TTL_SECONDS = 900; // 15 min app-level TTL
export const SIGNED_READ_TTL_DEFAULT = 300; // 5 min
export const SIGNED_READ_TTL_MAX = 3600; // 1 hour
export const VALIDATED_TTL_HOURS = 24;

export const SIGNED_READ_BUCKETS = [
  'property-photos',
  'generated-documents',
  'temp-uploads',
] as const;
