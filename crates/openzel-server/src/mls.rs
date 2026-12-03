//! Kiểm tra phần công khai của MLS trước khi nhận welcome và commit.
//! Server chỉ thấy cây khoá và commit, không có khoá nào để đọc tin.
//!
//! Không giữ thêm trạng thái: mỗi lần dựng lại cây từ `group_info` đang lưu.
//! Nội dung welcome không được xem; thiết bị nào không vào được sẽ tự vào sau.

use std::collections::HashMap;

use openmls::prelude::{tls_codec::*, *};
use openmls_rust_crypto::OpenMlsRustCrypto;
use uuid::Uuid;

/// Khoá chữ ký của thiết bị đang hoạt động, kèm chủ của nó.
pub(crate) type Devices = HashMap<Vec<u8>, Uuid>;

pub(crate) struct Sender<'a> {
    pub user: Uuid,
    pub key: &'a [u8],
}

fn load(provider: &OpenMlsRustCrypto, group_info: &[u8]) -> Option<(PublicGroup, Vec<u8>)> {
    let message = MlsMessageIn::tls_deserialize_exact(group_info).ok()?;
    let MlsMessageBodyIn::GroupInfo(info) = message.extract() else { return None };
    let tree = info.extensions().ratchet_tree()?.ratchet_tree().clone();
    // Lá cũ có thể đã quá hạn dùng của KeyPackage; hạn được xét lúc thêm vào.
    let (group, info) = PublicGroup::from_external_with_lifetime_policy(
        provider.crypto(),
        provider.storage(),
        tree,
        info,
        ProposalStore::new(),
        LeafNodeLifetimePolicy::Skip,
    )
    .ok()?;
    let context = info.group_context().tls_serialize_detached().ok()?;
    Some((group, context))
}

/// Khoá chữ ký -> danh tính ghi trong lá.
fn leaves(group: &PublicGroup) -> HashMap<Vec<u8>, Vec<u8>> {
    group
        .members()
        .map(|m| (m.signature_key, m.credential.serialized_content().to_vec()))
        .collect()
}

/// Lá phải là thiết bị đang hoạt động của đúng người ghi trong lá.
fn belongs(devices: &Devices, key: &[u8], identity: &[u8]) -> bool {
    devices.get(key).is_some_and(|user| user.to_string().as_bytes() == identity)
}

/// Nhóm mới: đúng mã nhóm, chỉ gồm thiết bị của người trong hội thoại, có máy gửi.
pub(crate) fn new_group(
    group_id: &str,
    group_info: &[u8],
    epoch: i64,
    sender: &Sender,
    devices: &Devices,
) -> Option<()> {
    let provider = OpenMlsRustCrypto::default();
    let (group, _) = load(&provider, group_info)?;
    let leaves = leaves(&group);
    (group.group_id().as_slice() == group_id.as_bytes()
        && i64::try_from(group.group_context().epoch().as_u64()).ok()? == epoch
        && belongs(devices, sender.key, leaves.get(sender.key)?)
        && devices.get(sender.key) == Some(&sender.user)
        && leaves.iter().all(|(key, identity)| belongs(devices, key, identity)))
    .then_some(())
}

/// Commit trên nhóm `previous`. Được phép:
/// Trả `true` nếu sau commit không còn lá nào ngoài `devices`.
///
/// - thiết bị trong nhóm xoá những thiết bị không còn hoạt động;
/// - thiết bị trong nhóm thêm thiết bị trong `devices`, nếu `may_add` (nhóm chat);
/// - thiết bị ngoài nhóm tự thêm chính mình (external commit).
pub(crate) fn commit(
    previous: &[u8],
    commit: &[u8],
    next: &[u8],
    sender: &Sender,
    devices: &Devices,
    may_add: bool,
) -> Option<bool> {
    let provider = OpenMlsRustCrypto::default();
    let (mut group, _) = load(&provider, previous)?;
    let before = leaves(&group);
    let message = MlsMessageIn::tls_deserialize_exact(commit).ok()?;
    // Commit mã hoá (PrivateMessage) bị từ chối ở đây vì server không kiểm tra được.
    let processed = group
        .process_message(provider.crypto(), message.try_into_protocol_message().ok()?)
        .ok()?;
    let external = match processed.sender() {
        openmls::prelude::Sender::NewMemberCommit => true,
        openmls::prelude::Sender::Member(index) => {
            // Người ký phải là chính máy đang gửi.
            if group.leaf(*index)?.signature_key().as_slice() != sender.key {
                return None;
            }
            false
        }
        _ => return None,
    };
    let ProcessedMessageContent::StagedCommitMessage(staged) = processed.into_content() else {
        return None;
    };
    if external && staged.update_path_leaf_node()?.signature_key().as_slice() != sender.key {
        return None;
    }
    group.merge_commit(provider.storage(), *staged).ok()?;
    let after = leaves(&group);

    if devices.get(sender.key) != Some(&sender.user) || !belongs(devices, sender.key, after.get(sender.key)?) {
        return None;
    }
    // Lá giữ nguyên thì không đổi được danh tính; lá mới chỉ có thể là máy gửi.
    let added_ok = after.iter().all(|(key, identity)| match before.get(key) {
        Some(old) => old == identity,
        None if external => key == sender.key,
        None => may_add && belongs(devices, key, identity),
    });
    let removed_ok = before.keys().all(|key| after.contains_key(key) || !devices.contains_key(key));
    // `group_info` mới phải mô tả đúng nhóm sau commit.
    let (_, context) = load(&OpenMlsRustCrypto::default(), next)?;
    (added_ok && removed_ok && context == group.group_context().tls_serialize_detached().ok()?)
        .then(|| after.keys().all(|key| devices.contains_key(key)))
}
