//! Hashing criptográfico `HMAC-SHA256` con sal de servidor para `device_id` (RF-16).

use std::fmt;
use std::sync::Arc;

use hmac::{Hmac, Mac};
use sha2::Sha256;
use thiserror::Error;

use crate::application::ports::DeviceHasher;
use crate::config::MIN_DEVICE_HASH_SALT_LEN;
use crate::domain::consensus::DeviceHash;

type HmacSha256 = Hmac<Sha256>;

/// Errores posibles al construir o ejecutar [`HmacDeviceHasher`].
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum CryptoError {
    /// La sal de servidor no alcanza la longitud mínima de seguridad.
    #[error("device hash salt must be at least {min_len} bytes long")]
    SaltTooShort {
        /// Longitud mínima requerida en bytes.
        min_len: usize,
    },

    /// Error interno al inicializar la clave HMAC.
    #[error("failed to initialize HMAC-SHA256 key")]
    InvalidKeyLength,
}

/// Hasheador determinista `HMAC-SHA256` para anonimizar `device_id` con sal secreta del servidor.
///
/// La sal nunca se expone en `Debug` y el hash producido ([`DeviceHash`]) no es reversible.
#[derive(Clone)]
pub struct HmacDeviceHasher {
    salt: Arc<[u8]>,
}

impl HmacDeviceHasher {
    /// Construye un nuevo [`HmacDeviceHasher`] validando la longitud mínima de la sal.
    pub fn new(salt: impl AsRef<[u8]>) -> Result<Self, CryptoError> {
        let bytes = salt.as_ref();
        if bytes.len() < MIN_DEVICE_HASH_SALT_LEN {
            return Err(CryptoError::SaltTooShort {
                min_len: MIN_DEVICE_HASH_SALT_LEN,
            });
        }
        Ok(Self {
            salt: Arc::from(bytes),
        })
    }

    /// Calcula el digest `HMAC-SHA256` de 32 bytes para un `device_id`.
    pub fn hash_device_id(&self, device_id: &str) -> Result<DeviceHash, CryptoError> {
        let mut mac =
            HmacSha256::new_from_slice(&self.salt).map_err(|_| CryptoError::InvalidKeyLength)?;
        mac.update(device_id.as_bytes());
        let digest: [u8; 32] = mac.finalize().into_bytes().into();
        Ok(DeviceHash::new(digest))
    }
}

impl DeviceHasher for HmacDeviceHasher {
    fn hash(&self, device_id: &str) -> Result<DeviceHash, CryptoError> {
        self.hash_device_id(device_id)
    }
}

impl fmt::Debug for HmacDeviceHasher {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HmacDeviceHasher")
            .field("salt", &"[REDACTED]")
            .finish()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SALT_A: &str = "server-secret-salt-alpha-0001";
    const SALT_B: &str = "server-secret-salt-bravo-0002";
    const DEVICE_1: &str = "android-device-anon-id-1234567890";
    const DEVICE_2: &str = "android-device-anon-id-0987654321";

    #[test]
    fn rejects_salt_shorter_than_minimum() {
        let err = HmacDeviceHasher::new("short-salt").expect_err("short salt must fail");
        assert_eq!(
            err,
            CryptoError::SaltTooShort {
                min_len: MIN_DEVICE_HASH_SALT_LEN
            }
        );
    }

    #[test]
    fn produces_deterministic_32_byte_hash_for_same_device_and_salt() {
        let hasher = HmacDeviceHasher::new(SALT_A).expect("valid salt");
        let first = hasher.hash_device_id(DEVICE_1).expect("hash succeeds");
        let second = hasher.hash_device_id(DEVICE_1).expect("hash succeeds");

        assert_eq!(first, second);
        assert_eq!(first.as_bytes().len(), 32);
    }

    #[test]
    fn hash_changes_with_different_salt_or_different_device_id() {
        let hasher_a = HmacDeviceHasher::new(SALT_A).expect("valid salt A");
        let hasher_b = HmacDeviceHasher::new(SALT_B).expect("valid salt B");

        let hash_a1 = hasher_a.hash_device_id(DEVICE_1).expect("hash a1");
        let hash_b1 = hasher_b.hash_device_id(DEVICE_1).expect("hash b1");
        let hash_a2 = hasher_a.hash_device_id(DEVICE_2).expect("hash a2");

        assert_ne!(
            hash_a1, hash_b1,
            "different salts must produce different hashes"
        );
        assert_ne!(
            hash_a1, hash_a2,
            "different device IDs must produce different hashes"
        );
    }

    #[test]
    fn debug_and_digest_never_expose_raw_salt_or_raw_device_id() {
        let hasher = HmacDeviceHasher::new(SALT_A).expect("valid salt");
        let hash = hasher.hash_device_id(DEVICE_1).expect("hash succeeds");

        let hasher_debug = format!("{hasher:?}");
        assert!(hasher_debug.contains("[REDACTED]"));
        assert!(!hasher_debug.contains(SALT_A));

        let hash_debug = format!("{hash:?}");
        assert!(!hash_debug.contains(DEVICE_1));
        assert!(!hash_debug.contains(SALT_A));
        assert!(
            !hash
                .as_bytes()
                .windows(DEVICE_1.len().min(32))
                .any(|w| w == &DEVICE_1.as_bytes()[..w.len()]),
            "digest bytes must not contain raw device_id"
        );
    }
}
