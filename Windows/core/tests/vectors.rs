//! Checks this implementation against /protocol/test-vectors (made by an independent
//! Python implementation).

use serde_json::Value;
use std::path::PathBuf;
use wavelink_core::{frame, names, rangemap::RangeMap, sas};

fn load(name: &str) -> Value {
    let p = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../protocol/test-vectors").join(name);
    serde_json::from_slice(&std::fs::read(p).unwrap()).unwrap()
}

fn unhex(s: &str) -> Vec<u8> {
    hex::decode(s).unwrap()
}

#[test]
fn crc32c_vectors() {
    for v in load("crc32c.json")["vectors"].as_array().unwrap() {
        let data = if let Some(a) = v.get("ascii") { a.as_str().unwrap().as_bytes().to_vec() } else { unhex(v["hex"].as_str().unwrap()) };
        assert_eq!(frame::crc32c(&data) as u64, v["crc32c"].as_u64().unwrap());
    }
}

#[test]
fn frame_vectors() {
    let f = load("frames.json");
    for v in f["vectors"].as_array().unwrap() {
        let payload = unhex(v["payloadHex"].as_str().unwrap());
        let ty = v["type"].as_u64().unwrap() as u8;
        let enc = frame::encode(ty, &payload);
        assert_eq!(hex::encode(&enc), v["frameHex"].as_str().unwrap());
        let h = frame::decode_header(&enc).unwrap();
        assert_eq!(h.msg_type, ty);
        assert_eq!(h.len as usize, payload.len());
        if ty == frame::t::DATA {
            let (file, off, crc) = frame::decode_data_header(&payload).unwrap();
            assert_eq!(file as u64, v["fileIndex"].as_u64().unwrap());
            assert_eq!(off, v["offset"].as_u64().unwrap());
            assert_eq!(crc as u64, v["crc32c"].as_u64().unwrap());
            let data = unhex(v["dataHex"].as_str().unwrap());
            assert_eq!(&payload[16..], &data[..]);
            assert_eq!(frame::encode_data_header(file, off, frame::crc32c(&data)), payload[..16]);
        }
    }
    for v in f["invalid"].as_array().unwrap() {
        assert!(frame::decode_header(&unhex(v["frameHex"].as_str().unwrap())).is_err(), "{}", v["why"]);
    }
}

#[test]
fn sas_vectors() {
    for v in load("sas.json")["vectors"].as_array().unwrap() {
        let a: [u8; 32] = unhex(v["a"].as_str().unwrap()).try_into().unwrap();
        let b: [u8; 32] = unhex(v["b"].as_str().unwrap()).try_into().unwrap();
        assert_eq!(sas::verification_code(&a, &b), v["code"].as_str().unwrap());
    }
}

#[test]
fn rangemap_vectors() {
    for v in load("rangemap.json")["vectors"].as_array().unwrap() {
        let size = v["size"].as_u64().unwrap();
        let cs = v["chunkSize"].as_u64().unwrap() as u32;
        let mut m = RangeMap::new(size, cs);
        assert_eq!(m.chunks(), v["chunks"].as_u64().unwrap());
        for d in v["done"].as_array().unwrap() {
            m.set_done(d.as_u64().unwrap(), 7);
        }
        assert_eq!(m.bitmap_b64(), v["bitmap"].as_str().unwrap());
        let want: Vec<[u64; 2]> = v["missing"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| [r[0].as_u64().unwrap(), r[1].as_u64().unwrap()])
            .collect();
        assert_eq!(m.missing(), want);
        let back = RangeMap::from_parts(size, cs, &m.bitmap_b64(), &m.crc_b64()).unwrap();
        assert_eq!(back, m);
    }
}

#[test]
fn name_vectors() {
    for v in load("names.json")["vectors"].as_array().unwrap() {
        assert_eq!(names::sanitize(v["input"].as_str().unwrap()), v["output"].as_str().unwrap(), "{}", v["input"]);
    }
}
