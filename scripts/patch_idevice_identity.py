#!/usr/bin/env python3
import sys
from pathlib import Path

root = Path(sys.argv[1])


def patch(path, replacements):
    source = path.read_text(encoding="utf-8")
    if "TreeNB[B1p]" in source:
        print(f"  B1p already present: {path.relative_to(root)}")
        return
    for old, new in replacements:
        count = source.count(old)
        if count != 1:
            raise SystemExit(f"FATAL[B1p]: {path.relative_to(root)} anchor count {count}: {old[:80]!r}")
        source = source.replace(old, new, 1)
    path.write_text(source, encoding="utf-8")
    print(f"  B1p patched: {path.relative_to(root)}")


patch(root / "idevice/src/remote_pairing/rp_pairing_file.rs", [
    ("    pub alt_irk: Option<Vec<u8>>,\n    pub generated_by: Option<String>,",
     "    pub alt_irk: Option<Vec<u8>>,\n    // TreeNB[B1p]: Host identity survives re-pairing and app restarts.\n    pub host_alt_irk: Option<Vec<u8>>,\n    pub generated_by: Option<String>,"),
    ("            alt_irk: None,\n            generated_by: Some(\"idevice\".to_string()),",
     "            alt_irk: None,\n            host_alt_irk: None,\n            generated_by: Some(\"idevice\".to_string()),"),
    ('''        if let Some(irk) = &self.alt_irk {
            dict.insert("alt_irk".into(), plist::Value::Data(irk.clone()));
        }
        plist_to_xml_bytes(&dict)''',
     '''        if let Some(irk) = &self.alt_irk {
            dict.insert("alt_irk".into(), plist::Value::Data(irk.clone()));
        }
        if let Some(irk) = &self.host_alt_irk {
            dict.insert("host_alt_irk".into(), plist::Value::Data(irk.clone()));
        }
        plist_to_xml_bytes(&dict)'''),
    ('''        let generated_by = p.remove("generated_by").and_then(|x| x.into_string());

        Ok(Self {''',
     '''        let host_alt_irk = match p.remove("host_alt_irk").and_then(|x| x.into_data()) {
            Some(irk) if irk.len() == 16 => Some(irk),
            Some(_) => {
                return Err(IdeviceError::Plist(plist::Error::missing_field(
                    "host_alt_irk (16 bytes)",
                )));
            }
            None => None,
        };

        let generated_by = p.remove("generated_by").and_then(|x| x.into_string());

        Ok(Self {'''),
    ("            identifier,\n            alt_irk,\n            generated_by,",
     "            identifier,\n            alt_irk,\n            host_alt_irk,\n            generated_by,"),
])

patch(root / "idevice/src/remote_pairing/responder.rs", [
    ('''/// a computer, so keep `model` a Mac identifier. The remaining fields can be left
/// at their defaults as pairing succeeds with empty `udid`/`identifier` and without
/// any `deviceKVSData`.''',
     '''/// a computer, so keep `model` a Mac identifier. TreeNB binds `identifier` to
/// the pairing-file identity before advertising; `udid` may remain empty.'''),
    ('''    /// Builds the TXT records to publish for the [`PAIRABLE_HOST_SERVICE_TYPE`]''',
     '''    // TreeNB[B1p]: One identity must be used by mDNS, the handshake and M6.
    pub fn bind_to_pairing_file(
        &mut self,
        pairing_file: &mut RpPairingFile,
    ) -> Result<(), IdeviceError> {
        if pairing_file.identifier.is_empty() {
            return Err(IdeviceError::UnexpectedResponse(
                "pairable host identifier is empty".into(),
            ));
        }
        self.identifier = pairing_file.identifier.clone();
        self.alt_irk = match pairing_file.host_alt_irk.as_deref() {
            Some(irk) if irk.len() == 16 => irk.try_into().unwrap(),
            Some(_) => {
                return Err(IdeviceError::UnexpectedResponse(
                    "pairable host altIRK must be 16 bytes".into(),
                ));
            }
            None => {
                pairing_file.host_alt_irk = Some(self.alt_irk.to_vec());
                self.alt_irk
            }
        };
        Ok(())
    }

    fn peer_device_info(&self) -> plist::Dictionary {
        let mut info = plist::Dictionary::new();
        info.insert("udid".into(), Value::String(self.udid.clone()));
        info.insert(
            "deviceKVSIncludesSensitiveInfo".into(),
            Value::Boolean(false),
        );
        info.insert("identifier".into(), Value::String(self.identifier.clone()));
        info.insert("name".into(), Value::String(self.name.clone()));
        info.insert("model".into(), Value::String(self.model.clone()));
        info
    }

    /// Builds the TXT records to publish for the [`PAIRABLE_HOST_SERVICE_TYPE`]'''),
    ('''        self.handshake().await?;
        let peer_device = self.pair_setup(pairing_file, pin_callback).await?;''',
     '''        self.host_info.bind_to_pairing_file(pairing_file)?;
        self.handshake().await?;
        let peer_device = self.pair_setup(pairing_file, pin_callback).await?;'''),
    ('''        let mut peer_info = plist::Dictionary::new();
        peer_info.insert("udid".into(), Value::String(self.host_info.udid.clone()));
        peer_info.insert(
            "deviceKVSIncludesSensitiveInfo".into(),
            Value::Boolean(false),
        );
        peer_info.insert(
            "identifier".into(),
            Value::String(self.host_info.identifier.clone()),
        );
        peer_info.insert("name".into(), Value::String(self.host_info.name.clone()));
        peer_info.insert("model".into(), Value::String(self.host_info.model.clone()));''',
     '''        let peer_info = self.host_info.peer_device_info();'''),
    ('''        let info = opack::plist_to_opack(&plist!({
            "altIRK": self.host_info.alt_irk.to_vec(),
            "btAddr": "11:22:33:44:55:66",
            "mac": vec![0x11u8, 0x22, 0x33, 0x44, 0x55, 0x66],
            "remotepairing_serial_number": "AAAAAAAAAAAA",
            "accountID": pairing_file.identifier.as_str(),
            "remotepairing_udid": self.host_info.udid.as_str(),
            "model": self.host_info.model.as_str(),
            "name": self.host_info.name.as_str()
        }));''',
     '''        let info = opack::plist_to_opack(&accessory_identity_info(
            &self.host_info,
            pairing_file,
        ));'''),
    ('''/// Split `data` into TLV entries of at most 255 bytes each (the TLV length limit).''',
     '''// TreeNB[B1p]: Keep M6 identity testable without a live device.
fn accessory_identity_info(
    host_info: &PairableHostInfo,
    pairing_file: &RpPairingFile,
) -> Value {
    plist!({
        "altIRK": host_info.alt_irk.to_vec(),
        "btAddr": "11:22:33:44:55:66",
        "mac": vec![0x11u8, 0x22, 0x33, 0x44, 0x55, 0x66],
        "remotepairing_serial_number": "AAAAAAAAAAAA",
        "accountID": pairing_file.identifier.as_str(),
        "remotepairing_udid": host_info.udid.as_str(),
        "model": host_info.model.as_str(),
        "name": host_info.name.as_str()
    })
}

/// Split `data` into TLV entries of at most 255 bytes each (the TLV length limit).'''),
])

responder = root / "idevice/src/remote_pairing/responder.rs"
source = responder.read_text(encoding="utf-8")
if "#[cfg(test)]\nmod treenb_identity_tests" not in source:
    source += '''

#[cfg(test)]
mod treenb_identity_tests {
    use super::*;

    #[test]
    fn treenb_pairable_host_identity_is_consistent_and_persistent() {
        let mut pairing_file = RpPairingFile::generate("TreeNB");
        let mut host_info = PairableHostInfo::generate("TreeNB", "Mac17,7");
        host_info.bind_to_pairing_file(&mut pairing_file).unwrap();
        let identifier = pairing_file.identifier.clone();
        let alt_irk = host_info.alt_irk;

        let txt: std::collections::BTreeMap<_, _> =
            host_info.mdns_txt_records(&identifier).into_iter().collect();
        assert_eq!(txt.get("identifier").unwrap(), &identifier);
        assert_eq!(host_info.peer_device_info()["identifier"], Value::String(identifier.clone()));

        let encoded = pairing_file.to_bytes();
        let mut restored = RpPairingFile::from_bytes(&encoded).unwrap();
        assert_eq!(restored.host_alt_irk.as_deref(), Some(alt_irk.as_slice()));
        let mut restored_host = PairableHostInfo::generate("TreeNB", "Mac17,7");
        restored_host.bind_to_pairing_file(&mut restored).unwrap();
        assert_eq!(restored_host.identifier, identifier);
        assert_eq!(restored_host.alt_irk, alt_irk);

        let info = opack::opack_to_plist(&opack::plist_to_opack(
            &accessory_identity_info(&restored_host, &restored),
        ))
        .unwrap();
        assert_eq!(info.get_by("accountID"), Some(&Value::String(identifier.clone())));
        assert_eq!(info.get_by("altIRK"), Some(&Value::Data(alt_irk.to_vec())));
    }

    #[test]
    fn treenb_pairable_host_rejects_invalid_persisted_identity() {
        let mut pairing_file = RpPairingFile::generate("TreeNB");
        pairing_file.host_alt_irk = Some(vec![0; 15]);
        let mut host_info = PairableHostInfo::generate("TreeNB", "Mac17,7");
        assert!(host_info.bind_to_pairing_file(&mut pairing_file).is_err());
        assert!(RpPairingFile::from_bytes(&pairing_file.to_bytes()).is_err());

        pairing_file.identifier.clear();
        pairing_file.host_alt_irk = None;
        assert!(host_info.bind_to_pairing_file(&mut pairing_file).is_err());
    }
}
'''
    responder.write_text(source, encoding="utf-8")

patch(root / "ffi/src/pairing_host.rs", [
    ("use std::ffi::{CStr, CString, c_char, c_void};",
     "use std::ffi::{CStr, CString, c_char, c_void};\nuse std::path::PathBuf;"),
    ('''#[unsafe(no_mangle)]
pub unsafe extern "C" fn pairable_host_prepare(
    name: *const c_char,
    model: *const c_char,
    allows_pinless_pairing: bool,
    out_handle: *mut *mut PairableHostHandle,''',
     '''#[unsafe(no_mangle)]
pub unsafe extern "C" fn pairable_host_prepare(
    name: *const c_char,
    model: *const c_char,
    allows_pinless_pairing: bool,
    out_handle: *mut *mut PairableHostHandle,
    out_service_id: *mut *mut c_char,
    out_txt_data: *mut *mut u8,
    out_txt_len: *mut usize,
    out_host_alt_irk: *mut u8,
) -> *mut IdeviceFfiError {
    unsafe {
        pairable_host_prepare_with_file(
            name,
            model,
            allows_pinless_pairing,
            std::ptr::null(),
            out_handle,
            out_service_id,
            out_txt_data,
            out_txt_len,
            out_host_alt_irk,
        )
    }
}

/// TreeNB[B1p]: Reuses the pairing file's long-term key, identifier and host altIRK.
/// The identity is saved before advertising so an interrupted handshake cannot
/// silently change the host's identity on the next attempt.
///
/// # Safety
/// Same as `pairable_host_prepare`; `pairing_file_path` may be NULL or a valid
/// null-terminated path.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn pairable_host_prepare_with_file(
    name: *const c_char,
    model: *const c_char,
    allows_pinless_pairing: bool,
    pairing_file_path: *const c_char,
    out_handle: *mut *mut PairableHostHandle,'''),
    ('''    let pairing_file = RpPairingFile::generate(name);
    let mut host_info = PairableHostInfo::generate(name, model);
    host_info.allows_pinless_pairing = allows_pinless_pairing;
    let service_id = pairing_file.identifier.clone();''',
     '''    let pairing_file_path = if pairing_file_path.is_null() {
        None
    } else {
        match unsafe { CStr::from_ptr(pairing_file_path) }.to_str() {
            Ok(path) => Some(PathBuf::from(path)),
            Err(_) => return ffi_err!(IdeviceError::FfiInvalidString),
        }
    };

    let prepared = run_sync_local(async {
        let mut pairing_file = match pairing_file_path.as_ref() {
            Some(path) => match tokio::fs::metadata(path).await {
                Ok(_) => RpPairingFile::read_from_file(path).await?,
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                    RpPairingFile::generate(name)
                }
                Err(error) => return Err(IdeviceError::Socket(error)),
            },
            None => RpPairingFile::generate(name),
        };
        let mut host_info = PairableHostInfo::generate(name, model);
        host_info.bind_to_pairing_file(&mut pairing_file)?;
        if let Some(path) = pairing_file_path {
            pairing_file.write_to_file(path).await?;
        }
        Ok::<_, IdeviceError>((pairing_file, host_info))
    });
    let (pairing_file, mut host_info) = match prepared {
        Ok(prepared) => prepared,
        Err(error) => return ffi_err!(error),
    };
    host_info.allows_pinless_pairing = allows_pinless_pairing;
    let service_id = pairing_file.identifier.clone();'''),
])

patch(root / "ffi/src/pairable_host.rs", [
    ('''        let mut pairing_file = RpPairingFile::generate(&name);
        let mut host_info = PairableHostInfo::generate(&name, &model);
        host_info.allows_pinless_pairing = allows_pinless_pairing;''',
     '''        let mut pairing_file = RpPairingFile::generate(&name);
        let mut host_info = PairableHostInfo::generate(&name, &model);
        // TreeNB[B1p]: 广播前绑定稳定 identifier 与持久 altIRK。
        host_info.bind_to_pairing_file(&mut pairing_file)?;
        host_info.allows_pinless_pairing = allows_pinless_pairing;'''),
])

patch(root / "tools/src/pair_host.rs", [
    ('''    let mut pairing_file = RpPairingFile::generate(&name);
    let mut host_info = PairableHostInfo::generate(&name, &model);
    host_info.allows_pinless_pairing = pinless;''',
     '''    let mut pairing_file = RpPairingFile::generate(&name);
    let mut host_info = PairableHostInfo::generate(&name, &model);
    // TreeNB[B1p]: CLI 的广播、握手与 M6 也使用同一身份。
    host_info
        .bind_to_pairing_file(&mut pairing_file)
        .expect("failed to bind pairable host identity");
    host_info.allows_pinless_pairing = pinless;'''),
])
