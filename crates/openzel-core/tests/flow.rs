use openzel_core::{Device, Incoming};
use std::sync::Arc;

const C: &str = "conversation-1";

fn pair() -> (Arc<Device>, Arc<Device>, Vec<u8>) {
    let a = Device::new("an".into()).unwrap();
    let b = Device::new("binh".into()).unwrap();
    let h = a.create_group(C.into(), b.key_package().unwrap()).unwrap();
    b.join(h.message).unwrap();
    (a, b, h.group_info)
}

fn send(from: &Device, to: &Device, text: &str) {
    let m = from.encrypt(C.into(), text.into()).unwrap();
    assert!(!m.windows(text.len()).any(|w| w == text.as_bytes()));
    assert_eq!(to.process(C.into(), m).unwrap(), Incoming::Application { plaintext: text.into() });
}

fn restart(d: Arc<Device>) -> Arc<Device> {
    Device::restore(d.export_state().unwrap()).unwrap()
}

#[test]
fn chat_survives_restart() {
    let (a, b, _) = pair();
    send(&a, &b, "chao Binh");
    send(&b, &a, "chao An");
    let (a, b) = (restart(a), restart(b));
    send(&a, &b, "sau khi khoi dong lai");
    send(&b, &a, "van doc duoc");
}

#[test]
fn offline_messages_decrypt_in_order() {
    let (a, b, _) = pair();
    let queued: Vec<_> = (0..20)
        .map(|i| a.encrypt(C.into(), format!("tin {i}").into_bytes()).unwrap())
        .collect();
    let b = restart(b);
    for (i, m) in queued.into_iter().enumerate() {
        let plaintext = format!("tin {i}").into_bytes();
        assert_eq!(b.process(C.into(), m).unwrap(), Incoming::Application { plaintext });
    }
}

#[test]
fn new_device_replaces_old_one() {
    let (a, old, group_info) = pair();
    send(&a, &old, "truoc khi doi may");
    let new = Device::new("binh".into()).unwrap();
    let join = new.join_external(group_info).unwrap();
    assert_eq!(a.process(C.into(), join.message.clone()).unwrap(), Incoming::Commit);
    // Máy mới bị tắt giữa hai bước vẫn làm tiếp được.
    let new = restart(new);
    let remove = new.remove_old_devices(C.into()).unwrap().expect("phai co may cu");
    assert_eq!(a.process(C.into(), remove.message.clone()).unwrap(), Incoming::Commit);
    assert_eq!(a.member_count(C.into()).unwrap(), 2, "may cu phai bi xoa");
    assert!(new.remove_old_devices(C.into()).unwrap().is_none());
    send(&a, &new, "gui may moi");
    send(&new, &a, "tra loi tu may moi");
    old.process(C.into(), join.message).unwrap();
    old.process(C.into(), remove.message).unwrap();
    let later = a.encrypt(C.into(), b"bi mat".to_vec()).unwrap();
    assert!(old.process(C.into(), later).is_err());
}

#[test]
fn simultaneous_start_loser_switches_group() {
    let a = Device::new("an".into()).unwrap();
    let b = Device::new("binh".into()).unwrap();
    let from_a = a.create_group(C.into(), b.key_package().unwrap()).unwrap();
    b.create_group(C.into(), a.key_package().unwrap()).unwrap();
    b.discard_group(C.into()).unwrap();
    b.join(from_a.message).unwrap();
    send(&b, &a, "gui lai");
    send(&a, &b, "nhan duoc");
}

#[test]
fn sender_cannot_decrypt_own_message() {
    let (a, _, _) = pair();
    let m = a.encrypt(C.into(), b"cua toi".to_vec()).unwrap();
    assert!(a.process(C.into(), m).is_err());
}

#[test]
fn last_resort_package_works_twice() {
    let b = Device::new("binh".into()).unwrap();
    let package = b.last_resort_key_package().unwrap();
    for (name, id) in [("an", "c1"), ("chi", "c2")] {
        let other = Device::new(name.into()).unwrap();
        let h = other.create_group(id.into(), package.clone()).unwrap();
        b.join(h.message).unwrap();
    }
}

#[test]
fn safety_number_matches_and_changes_with_new_key() {
    let (a, b, group_info) = pair();
    let before = a.safety_number(C.into()).unwrap();
    assert_eq!(before, b.safety_number(C.into()).unwrap());
    assert_eq!(before.split(' ').count(), 12);
    let new = Device::new("binh".into()).unwrap();
    let join = new.join_external(group_info).unwrap();
    a.process(C.into(), join.message).unwrap();
    let remove = new.remove_old_devices(C.into()).unwrap().unwrap();
    a.process(C.into(), remove.message).unwrap();
    let after = a.safety_number(C.into()).unwrap();
    assert_ne!(before, after);
    assert_eq!(after, new.safety_number(C.into()).unwrap());
}
