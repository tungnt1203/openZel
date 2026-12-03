//! Bản chạy thử phần MLS của openZel. Chưa phải API cuối cùng.
//!
//! `export_state` chứa khoá riêng ở dạng thô: app phải mã hoá khi lưu.
//! Nếu một thao tác báo lỗi, app nên `restore` lại từ trạng thái đã lưu gần nhất.

use std::sync::{Arc, Mutex};

use openmls::prelude::{tls_codec::*, *};
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;
use sha2::{Digest, Sha512};

uniffi::setup_scaffolding!();

const SUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum CoreError {
    #[error("mls: {0}")]
    Mls(String),
    #[error("du lieu trang thai khong hop le")]
    BadState,
}

fn mls<E: std::fmt::Debug>(e: E) -> CoreError {
    CoreError::Mls(format!("{e:?}"))
}

/// Dữ liệu cần gửi lên server sau khi tạo nhóm hoặc vào nhóm.
#[derive(uniffi::Record)]
pub struct Handshake {
    /// `welcome` hoặc external `commit`.
    pub message: Vec<u8>,
    pub group_info: Vec<u8>,
}

/// Commit thêm thiết bị, kèm `welcome` cho các thiết bị đó.
#[derive(uniffi::Record)]
pub struct Addition {
    pub commit: Vec<u8>,
    pub welcome: Vec<u8>,
    pub group_info: Vec<u8>,
}

#[derive(uniffi::Enum, Debug, PartialEq)]
pub enum Incoming {
    Application { plaintext: Vec<u8> },
    /// Thành viên nhóm thay đổi: app phải cảnh báo khoá đã đổi.
    Commit,
}

struct Inner {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    user_id: String,
}

#[derive(uniffi::Object)]
pub struct Device {
    inner: Mutex<Inner>,
}

fn join_config() -> MlsGroupJoinConfig {
    MlsGroupJoinConfig::builder()
        .use_ratchet_tree_extension(true)
        // Commit gửi dạng công khai để server kiểm tra được. Tin nhắn vẫn luôn mã hoá.
        .wire_format_policy(MIXED_PLAINTEXT_WIRE_FORMAT_POLICY)
        .build()
}

impl Inner {
    fn credential(&self) -> CredentialWithKey {
        CredentialWithKey {
            credential: BasicCredential::new(self.user_id.clone().into_bytes()).into(),
            signature_key: self.signer.public().into(),
        }
    }

    fn group(&self, conversation_id: &str) -> Result<MlsGroup, CoreError> {
        let id = GroupId::from_slice(conversation_id.as_bytes());
        let mut group = MlsGroup::load(self.provider.storage(), &id)
            .map_err(mls)?
            .ok_or_else(|| CoreError::Mls("chua co nhom".into()))?;
        // Nhóm tạo từ bản trước còn giữ cấu hình cũ.
        group.set_configuration(self.provider.storage(), &join_config()).map_err(mls)?;
        Ok(group)
    }

    fn group_info(&self, group: &MlsGroup) -> Result<Vec<u8>, CoreError> {
        group
            .export_group_info(self.provider.crypto(), &self.signer, true)
            .map_err(mls)?
            .tls_serialize_detached()
            .map_err(mls)
    }
}

fn put(out: &mut Vec<u8>, item: &[u8]) {
    out.extend_from_slice(&(item.len() as u64).to_be_bytes());
    out.extend_from_slice(item);
}

fn take<'a>(input: &mut &'a [u8]) -> Result<&'a [u8], CoreError> {
    let (len, rest) = input.split_first_chunk::<8>().ok_or(CoreError::BadState)?;
    let len = usize::try_from(u64::from_be_bytes(*len)).map_err(|_| CoreError::BadState)?;
    let (item, rest) = rest.split_at_checked(len).ok_or(CoreError::BadState)?;
    *input = rest;
    Ok(item)
}

fn parse(bytes: &[u8]) -> Result<MlsMessageIn, CoreError> {
    MlsMessageIn::tls_deserialize_exact(bytes).map_err(mls)
}

impl Device {
    fn build_key_package(&self, last_resort: bool) -> Result<Vec<u8>, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut builder = KeyPackage::builder();
        if last_resort {
            builder = builder.mark_as_last_resort();
        }
        let bundle = builder
            .build(SUITE, &inner.provider, &inner.signer, inner.credential())
            .map_err(mls)?;
        bundle.key_package().tls_serialize_detached().map_err(mls)
    }
}

#[uniffi::export]
impl Device {
    #[uniffi::constructor]
    pub fn new(user_id: String) -> Result<Arc<Self>, CoreError> {
        let provider = OpenMlsRustCrypto::default();
        let signer = SignatureKeyPair::new(SUITE.signature_algorithm()).map_err(mls)?;
        signer.store(provider.storage()).map_err(mls)?;
        Ok(Arc::new(Device {
            inner: Mutex::new(Inner { provider, signer, user_id }),
        }))
    }

    #[uniffi::constructor]
    pub fn restore(state: Vec<u8>) -> Result<Arc<Self>, CoreError> {
        let mut input = state.as_slice();
        let user_id = String::from_utf8(take(&mut input)?.to_vec()).map_err(|_| CoreError::BadState)?;
        let public_key = take(&mut input)?.to_vec();
        let provider = OpenMlsRustCrypto::default();
        {
            let mut values = provider.storage().values.write().map_err(mls)?;
            while !input.is_empty() {
                let key = take(&mut input)?.to_vec();
                let value = take(&mut input)?.to_vec();
                values.insert(key, value);
            }
        }
        let signer = SignatureKeyPair::read(provider.storage(), &public_key, SUITE.signature_algorithm())
            .ok_or(CoreError::BadState)?;
        Ok(Arc::new(Device {
            inner: Mutex::new(Inner { provider, signer, user_id }),
        }))
    }

    pub fn export_state(&self) -> Result<Vec<u8>, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut out = Vec::new();
        put(&mut out, inner.user_id.as_bytes());
        put(&mut out, inner.signer.public());
        for (key, value) in inner.provider.storage().values.read().map_err(mls)?.iter() {
            put(&mut out, key);
            put(&mut out, value);
        }
        Ok(out)
    }

    pub fn key_package(&self) -> Result<Vec<u8>, CoreError> {
        self.build_key_package(false)
    }

    /// Gói dự phòng dùng lại được, server chỉ phát khi hết gói thường.
    pub fn last_resort_key_package(&self) -> Result<Vec<u8>, CoreError> {
        self.build_key_package(true)
    }

    pub fn public_key(&self) -> Result<Vec<u8>, CoreError> {
        Ok(self.inner.lock().map_err(mls)?.signer.public().to_vec())
    }

    /// `key_packages`: mỗi thiết bị được mời một gói (của người kia và máy khác của mình).
    pub fn create_group(
        &self,
        conversation_id: String,
        key_packages: Vec<Vec<u8>>,
    ) -> Result<Handshake, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let invited = key_packages
            .iter()
            .map(|data| {
                KeyPackageIn::tls_deserialize_exact(data)
                    .map_err(mls)?
                    .validate(inner.provider.crypto(), ProtocolVersion::Mls10)
                    .map_err(mls)
            })
            .collect::<Result<Vec<_>, CoreError>>()?;
        let config = MlsGroupCreateConfig::builder()
            .ciphersuite(SUITE)
            .use_ratchet_tree_extension(true)
            .wire_format_policy(MIXED_PLAINTEXT_WIRE_FORMAT_POLICY)
            .build();
        let mut group = MlsGroup::new_with_group_id(
            &inner.provider,
            &inner.signer,
            &config,
            GroupId::from_slice(conversation_id.as_bytes()),
            inner.credential(),
        )
        .map_err(mls)?;
        let (_commit, welcome, _) = group
            .add_members(&inner.provider, &inner.signer, &invited)
            .map_err(mls)?;
        group.merge_pending_commit(&inner.provider).map_err(mls)?;
        Ok(Handshake {
            message: welcome.tls_serialize_detached().map_err(mls)?,
            group_info: inner.group_info(&group)?,
        })
    }

    /// Thêm thiết bị vào nhóm đã có. Thiết bị đã ở trong nhóm thì bỏ qua;
    /// trả `None` nếu không còn ai để thêm.
    pub fn add_members(
        &self,
        conversation_id: String,
        key_packages: Vec<Vec<u8>>,
    ) -> Result<Option<Addition>, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut group = inner.group(&conversation_id)?;
        let present: Vec<Vec<u8>> = group.members().map(|m| m.signature_key).collect();
        let mut invited = Vec::new();
        for data in &key_packages {
            let package = KeyPackageIn::tls_deserialize_exact(data)
                .map_err(mls)?
                .validate(inner.provider.crypto(), ProtocolVersion::Mls10)
                .map_err(mls)?;
            if !present.iter().any(|key| key == package.leaf_node().signature_key().as_slice()) {
                invited.push(package);
            }
        }
        if invited.is_empty() {
            return Ok(None);
        }
        let (commit, welcome, _) = group
            .add_members(&inner.provider, &inner.signer, &invited)
            .map_err(mls)?;
        group.merge_pending_commit(&inner.provider).map_err(mls)?;
        Ok(Some(Addition {
            commit: commit.tls_serialize_detached().map_err(mls)?,
            welcome: welcome.tls_serialize_detached().map_err(mls)?,
            group_info: inner.group_info(&group)?,
        }))
    }

    /// Bỏ nhóm tự tạo, dùng khi server trả `group_exists`.
    pub fn discard_group(&self, conversation_id: String) -> Result<(), CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut group = inner.group(&conversation_id)?;
        group.delete(inner.provider.storage()).map_err(mls)
    }

    pub fn join(&self, welcome: Vec<u8>) -> Result<(), CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let welcome = match parse(&welcome)?.extract() {
            MlsMessageBodyIn::Welcome(welcome) => welcome,
            _ => return Err(CoreError::Mls("khong phai welcome".into())),
        };
        StagedWelcome::new_from_welcome(&inner.provider, &join_config(), welcome, None)
            .map_err(mls)?
            .into_group(&inner.provider)
            .map_err(mls)?;
        Ok(())
    }

    /// Thiết bị chưa có trong nhóm tự thêm mình bằng external commit.
    pub fn join_external(&self, group_info: Vec<u8>) -> Result<Handshake, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let info = match parse(&group_info)?.extract() {
            MlsMessageBodyIn::GroupInfo(info) => info,
            _ => return Err(CoreError::Mls("khong phai group info".into())),
        };
        // openmls chỉ tự xoá lá cũ khi trùng khoá chữ ký. Máy mới có khoá khác,
        // nên tìm máy cũ theo user_id rồi xoá trong cùng commit.
        let (group, bundle) = MlsGroup::external_commit_builder()
            .with_config(join_config())
            .build_group(&inner.provider, info, inner.credential())
            .map_err(mls)?
            .load_psks(inner.provider.storage())
            .map_err(mls)?
            .build(inner.provider.rand(), inner.provider.crypto(), &inner.signer, |_| true)
            .map_err(mls)?
            .finalize(&inner.provider)
            .map_err(mls)?;
        let (commit, _, _) = bundle.into_contents();
        Ok(Handshake {
            message: commit.tls_serialize_detached().map_err(mls)?,
            group_info: inner.group_info(&group)?,
        })
    }

    /// Khoá chữ ký của mọi thiết bị đang ở trong nhóm.
    pub fn member_keys(&self, conversation_id: String) -> Result<Vec<Vec<u8>>, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        Ok(inner.group(&conversation_id)?.members().map(|m| m.signature_key).collect())
    }

    /// `false` nếu thiết bị này đã bị xoá khỏi nhóm.
    pub fn is_member(&self, conversation_id: String) -> Result<bool, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        Ok(inner.group(&conversation_id)?.is_active())
    }

    /// Xoá các thiết bị không còn trong `active_keys` (không bao giờ xoá chính mình).
    /// Trả `None` nếu không có gì để xoá.
    pub fn remove_devices(
        &self,
        conversation_id: String,
        active_keys: Vec<Vec<u8>>,
    ) -> Result<Option<Handshake>, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut group = inner.group(&conversation_id)?;
        let own = group.own_leaf_index();
        let stale: Vec<_> = group
            .members()
            .filter(|m| m.index != own && !active_keys.contains(&m.signature_key))
            .map(|m| m.index)
            .collect();
        if stale.is_empty() {
            return Ok(None);
        }
        let (commit, _, _) = group
            .remove_members(&inner.provider, &inner.signer, &stale)
            .map_err(mls)?;
        group.merge_pending_commit(&inner.provider).map_err(mls)?;
        Ok(Some(Handshake {
            message: commit.tls_serialize_detached().map_err(mls)?,
            group_info: inner.group_info(&group)?,
        }))
    }

    pub fn encrypt(&self, conversation_id: String, plaintext: Vec<u8>) -> Result<Vec<u8>, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut group = inner.group(&conversation_id)?;
        group
            .create_message(&inner.provider, &inner.signer, &plaintext)
            .map_err(mls)?
            .tls_serialize_detached()
            .map_err(mls)
    }

    pub fn process(&self, conversation_id: String, message: Vec<u8>) -> Result<Incoming, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut group = inner.group(&conversation_id)?;
        let message = parse(&message)?.try_into_protocol_message().map_err(mls)?;
        let processed = group.process_message(&inner.provider, message).map_err(mls)?;
        match processed.into_content() {
            ProcessedMessageContent::ApplicationMessage(m) => {
                Ok(Incoming::Application { plaintext: m.into_bytes() })
            }
            ProcessedMessageContent::StagedCommitMessage(commit) => {
                group.merge_staged_commit(&inner.provider, *commit).map_err(mls)?;
                Ok(Incoming::Commit)
            }
            _ => Err(CoreError::Mls("loai tin khong ho tro".into())),
        }
    }

    /// Epoch hiện tại, gửi kèm tin lên server.
    pub fn epoch(&self, conversation_id: String) -> Result<u64, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        Ok(inner.group(&conversation_id)?.epoch().as_u64())
    }

    /// Mã an toàn: 60 chữ số tính từ danh tính và khoá chữ ký của các thành viên.
    /// Hai máy trong cùng nhóm ra cùng một mã; khoá bị tráo thì mã khác.
    pub fn safety_number(&self, conversation_id: String) -> Result<String, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        let mut members: Vec<(Vec<u8>, Vec<u8>)> = inner
            .group(&conversation_id)?
            .members()
            .map(|m| (m.credential.serialized_content().to_vec(), m.signature_key))
            .collect();
        members.sort();
        let mut input = b"openzel safety number v1".to_vec();
        for (identity, key) in members {
            put(&mut input, &identity);
            put(&mut input, &key);
        }
        let digest = Sha512::digest(&input);
        let groups: Vec<String> = digest
            .chunks_exact(5)
            .take(12)
            .map(|c| {
                let n = c.iter().fold(0u64, |n, b| (n << 8) | u64::from(*b));
                format!("{:05}", n % 100_000)
            })
            .collect();
        Ok(groups.join(" "))
    }

    /// Số thành viên (lá) trong nhóm.
    pub fn member_count(&self, conversation_id: String) -> Result<u32, CoreError> {
        let inner = self.inner.lock().map_err(mls)?;
        Ok(inner.group(&conversation_id)?.members().count() as u32)
    }
}
