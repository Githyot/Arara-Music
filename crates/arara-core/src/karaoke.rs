//! Karaoke: splits a song into an instrumental and a vocal track, so the
//! player can play the instrumental and mix the voice back at any level.
//!
//! The split is spectral centre extraction: in a studio mix the lead voice
//! sits in the middle (same sound in both channels), while most instruments
//! are spread left and right. Each short slice of the song (STFT, 4096
//! samples) is split per frequency into the part that is identical in both
//! channels (voice) and the rest. Bass and kick (below ~130 Hz) and cymbals
//! (above ~9 kHz) always stay in the instrumental. The two parts add up to the
//! original exactly, so "voice at 100 %" sounds like the song.
//!
//! It runs while decoding (a few MB of RAM, ~1–3 s per song on one core) and
//! writes two 16-bit WAV files into the cache. Limits: instruments that are
//! also in the middle (snare, mono piano) get quieter with the voice, and a
//! song recorded in mono can't be split.

use std::f32::consts::PI;
use std::fs::{self, File};
use std::io::{BufWriter, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use rustfft::num_complex::Complex32;
use rustfft::{Fft, FftPlanner};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

/// Bump when the algorithm changes: old stems are made again.
pub const VERSION: u32 = 1;

const N: usize = 4096;
const HOP: usize = N / 4;
const LOW_HZ: f32 = 130.0;
const HIGH_HZ: f32 = 9000.0;

#[derive(Debug, thiserror::Error)]
pub enum KaraokeError {
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("decode: {0}")]
    Decode(String),
    #[error("mono")]
    Mono,
}

impl From<SymError> for KaraokeError {
    fn from(e: SymError) -> Self {
        match e {
            SymError::IoError(io) => KaraokeError::Io(io),
            other => KaraokeError::Decode(other.to_string()),
        }
    }
}

/// The two files of a split song.
#[derive(Debug, Clone)]
pub struct Stems {
    pub instrumental: PathBuf,
    pub vocals: PathBuf,
}

/// Where the stems of a song live in the cache (same song + same file date →
/// same names, so a split is done only once).
pub fn stem_paths(cache: &Path, track_id: i64, mtime: i64) -> Stems {
    let base = format!("{track_id}-{mtime}-v{VERSION}");
    Stems {
        instrumental: cache.join(format!("{base}.inst.wav")),
        vocals: cache.join(format!("{base}.voc.wav")),
    }
}

/// Stems from the cache, or split the song now. `progress` gets 0..1.
/// `cap_bytes` limits the cache: the oldest splits are removed.
pub fn cached_or_split(
    cache: &Path,
    track_id: i64,
    mtime: i64,
    src: &Path,
    cap_bytes: u64,
    progress: &mut dyn FnMut(f32),
) -> Result<Stems, KaraokeError> {
    fs::create_dir_all(cache)?;
    let st = stem_paths(cache, track_id, mtime);
    if st.instrumental.exists() && st.vocals.exists() {
        touch(&st.instrumental);
        touch(&st.vocals);
        return Ok(st);
    }
    let mono_mark = cache.join(format!("{track_id}-{mtime}-v{VERSION}.mono"));
    if mono_mark.exists() {
        return Err(KaraokeError::Mono);
    }
    let tmp_i = st.instrumental.with_extension("part");
    let tmp_v = st.vocals.with_extension("part");
    match split_file(src, &tmp_i, &tmp_v, progress) {
        Ok(()) => {
            fs::rename(&tmp_i, &st.instrumental)?;
            fs::rename(&tmp_v, &st.vocals)?;
            prune(cache, cap_bytes, &[&st.instrumental, &st.vocals]);
            Ok(st)
        }
        Err(e) => {
            let _ = fs::remove_file(&tmp_i);
            let _ = fs::remove_file(&tmp_v);
            if matches!(e, KaraokeError::Mono) {
                let _ = File::create(&mono_mark);
            }
            Err(e)
        }
    }
}

fn touch(p: &Path) {
    if let Ok(f) = File::options().append(true).open(p) {
        let _ = f.set_modified(std::time::SystemTime::now());
    }
}

/// Keep the cache under `cap` bytes, oldest first (never the files in `keep`).
pub fn prune(cache: &Path, cap: u64, keep: &[&Path]) {
    let Ok(rd) = fs::read_dir(cache) else { return };
    let mut files: Vec<(std::time::SystemTime, u64, PathBuf)> = rd
        .flatten()
        .filter_map(|e| {
            let m = e.metadata().ok()?;
            m.is_file().then(|| (m.modified().unwrap_or(std::time::UNIX_EPOCH), m.len(), e.path()))
        })
        .collect();
    let mut total: u64 = files.iter().map(|f| f.1).sum();
    files.sort_by_key(|f| f.0);
    for (_, len, p) in files {
        if total <= cap {
            break;
        }
        if keep.iter().any(|k| *k == p.as_path()) {
            continue;
        }
        if fs::remove_file(&p).is_ok() {
            total = total.saturating_sub(len);
        }
    }
}

/// Decode `src` and write the instrumental and vocal WAV files.
pub fn split_file(src: &Path, out_inst: &Path, out_voc: &Path, progress: &mut dyn FnMut(f32)) -> Result<(), KaraokeError> {
    let file = File::open(src)?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = src.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let probed = symphonia::default::get_probe().format(
        &hint,
        mss,
        &FormatOptions { enable_gapless: true, ..Default::default() },
        &MetadataOptions::default(),
    )?;
    let mut format = probed.format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
        .ok_or_else(|| KaraokeError::Decode("no audio track".into()))?;
    let track_id = track.id;
    let total_frames = track.codec_params.n_frames.unwrap_or(0);
    let mut decoder = symphonia::default::get_codecs().make(&track.codec_params, &DecoderOptions::default())?;

    let mut sep: Option<Splitter> = None;
    let mut buf: Option<SampleBuffer<f32>> = None;
    let mut last_report = 0.0f32;
    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(SymError::ResetRequired) => break,
            Err(e) => return Err(e.into()),
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymError::DecodeError(_)) => continue,
            Err(e) => return Err(e.into()),
        };
        let spec = *decoded.spec();
        let ch = spec.channels.count();
        if ch < 2 {
            return Err(KaraokeError::Mono);
        }
        if buf.as_ref().map(|b| b.capacity() < decoded.capacity() * ch).unwrap_or(true) {
            buf = Some(SampleBuffer::new(decoded.capacity() as u64, spec));
        }
        let b = buf.as_mut().unwrap();
        b.copy_interleaved_ref(decoded);
        if sep.is_none() {
            sep = Some(Splitter::new(spec.rate, out_inst, out_voc)?);
        }
        let s = sep.as_mut().unwrap();
        s.push(b.samples(), ch)?;
        if total_frames > 0 {
            let p = (s.frames_in as f32 / total_frames as f32).min(1.0);
            if p - last_report >= 0.02 {
                last_report = p;
                progress(p);
            }
        }
    }
    let s = sep.ok_or_else(|| KaraokeError::Decode("no audio".into()))?;
    let mono = s.finish()?;
    progress(1.0);
    if mono {
        return Err(KaraokeError::Mono);
    }
    Ok(())
}

/// Streaming STFT splitter (weighted overlap-add, sqrt-Hann windows, 75 %
/// overlap): keeps only one window of samples per channel.
struct Splitter {
    fft: Arc<dyn Fft<f32>>,
    ifft: Arc<dyn Fft<f32>>,
    win: Vec<f32>,
    lo_bin: usize,
    hi_bin: usize,
    rate: u32,
    // input history (last N samples), filled up to `fill`
    in_l: Vec<f32>,
    in_r: Vec<f32>,
    fill: usize,
    // overlap-add accumulators for both outputs, both channels
    acc: [Vec<f32>; 4],
    mask_prev: Vec<f32>,
    scratch: [Vec<Complex32>; 2],
    vbuf: [Vec<Complex32>; 2],
    fft_scratch: Vec<Complex32>,
    // the STFT delays the output by N-HOP samples; those first samples are dropped
    skip: usize,
    frames_in: u64,
    frames_out: u64,
    // energy of the voice part vs the whole song (in the voice band), to spot mono songs
    e_voice: f64,
    e_total: f64,
    inst: WavWriter,
    voc: WavWriter,
}

impl Splitter {
    fn new(rate: u32, out_inst: &Path, out_voc: &Path) -> Result<Self, KaraokeError> {
        let mut planner = FftPlanner::<f32>::new();
        let fft = planner.plan_fft_forward(N);
        let ifft = planner.plan_fft_inverse(N);
        let scratch_len = fft.get_inplace_scratch_len().max(ifft.get_inplace_scratch_len());
        // periodic sqrt-Hann: analysis × synthesis = Hann, which sums to 2 at hop N/4
        let win: Vec<f32> = (0..N).map(|i| (0.5 - 0.5 * (2.0 * PI * i as f32 / N as f32).cos()).sqrt()).collect();
        let bin_hz = rate as f32 / N as f32;
        Ok(Splitter {
            fft,
            ifft,
            win,
            lo_bin: (LOW_HZ / bin_hz).round() as usize,
            hi_bin: ((HIGH_HZ / bin_hz).round() as usize).min(N / 2),
            rate,
            in_l: vec![0.0; N],
            in_r: vec![0.0; N],
            fill: N - HOP,
            acc: [vec![0.0; N], vec![0.0; N], vec![0.0; N], vec![0.0; N]],
            mask_prev: vec![0.0; N / 2 + 1],
            scratch: [vec![Complex32::default(); N], vec![Complex32::default(); N]],
            vbuf: [vec![Complex32::default(); N], vec![Complex32::default(); N]],
            fft_scratch: vec![Complex32::default(); scratch_len],
            skip: N - HOP,
            frames_in: 0,
            frames_out: 0,
            e_voice: 0.0,
            e_total: 0.0,
            inst: WavWriter::create(out_inst, rate)?,
            voc: WavWriter::create(out_voc, rate)?,
        })
    }

    fn push(&mut self, interleaved: &[f32], ch: usize) -> Result<(), KaraokeError> {
        for f in interleaved.chunks_exact(ch) {
            self.in_l[self.fill] = f[0];
            self.in_r[self.fill] = f[1];
            self.fill += 1;
            self.frames_in += 1;
            if self.fill == N {
                self.process_frame()?;
            }
        }
        Ok(())
    }

    fn process_frame(&mut self) -> Result<(), KaraokeError> {
        let [ref mut sl, ref mut sr] = self.scratch;
        for i in 0..N {
            sl[i] = Complex32::new(self.in_l[i] * self.win[i], 0.0);
            sr[i] = Complex32::new(self.in_r[i] * self.win[i], 0.0);
        }
        self.fft.process_with_scratch(sl, &mut self.fft_scratch);
        self.fft.process_with_scratch(sr, &mut self.fft_scratch);

        // sl/sr become the instrumental, vl/vr the voice
        let mut vl = std::mem::take(&mut self.vbuf[0]);
        let mut vr = std::mem::take(&mut self.vbuf[1]);
        let edge = 4usize; // bins of soft fade at the band edges
        for k in 0..=N / 2 {
            let l = sl[k];
            let r = sr[k];
            let pl = l.norm_sqr();
            let pr = r.norm_sqr();
            let tot = pl + pr;
            let mut m = 0.0f32;
            if k >= self.lo_bin.saturating_sub(edge) && k <= self.hi_bin + edge && tot > 1e-12 {
                // 1 when both channels carry the same thing (same level, same phase)
                let coh = (2.0 * (l * r.conj()).re / tot).max(0.0);
                let x = ((coh - 0.6) / 0.35).clamp(0.0, 1.0);
                m = x * x * (3.0 - 2.0 * x);
                // soft band edges
                let band = if k < self.lo_bin {
                    1.0 - (self.lo_bin - k) as f32 / (edge + 1) as f32
                } else if k > self.hi_bin {
                    1.0 - (k - self.hi_bin) as f32 / (edge + 1) as f32
                } else {
                    1.0
                };
                m *= band.clamp(0.0, 1.0);
                // a little smoothing in time against "musical noise"
                m = 0.7 * m + 0.3 * self.mask_prev[k];
                if k >= self.lo_bin && k <= self.hi_bin {
                    self.e_voice += (m * m * tot) as f64;
                    self.e_total += tot as f64;
                }
            }
            self.mask_prev[k] = m;
            vl[k] = l * m;
            vr[k] = r * m;
            sl[k] = l * (1.0 - m);
            sr[k] = r * (1.0 - m);
            if k > 0 && k < N / 2 {
                vl[N - k] = vl[k].conj();
                vr[N - k] = vr[k].conj();
                sl[N - k] = sl[k].conj();
                sr[N - k] = sr[k].conj();
            }
        }
        self.ifft.process_with_scratch(sl, &mut self.fft_scratch);
        self.ifft.process_with_scratch(sr, &mut self.fft_scratch);
        self.ifft.process_with_scratch(&mut vl, &mut self.fft_scratch);
        self.ifft.process_with_scratch(&mut vr, &mut self.fft_scratch);
        // 1/N for the inverse FFT, 1/2 for the Hann overlap sum
        let g = 1.0 / (N as f32 * 2.0);
        for i in 0..N {
            let w = self.win[i] * g;
            self.acc[0][i] += sl[i].re * w;
            self.acc[1][i] += sr[i].re * w;
            self.acc[2][i] += vl[i].re * w;
            self.acc[3][i] += vr[i].re * w;
        }
        self.vbuf = [vl, vr];
        // the first HOP samples are complete now
        self.emit(HOP)?;
        for a in self.acc.iter_mut() {
            a.copy_within(HOP.., 0);
            a[N - HOP..].fill(0.0);
        }
        self.in_l.copy_within(HOP.., 0);
        self.in_r.copy_within(HOP.., 0);
        self.fill = N - HOP;
        Ok(())
    }

    fn emit(&mut self, n: usize) -> Result<(), KaraokeError> {
        let start = self.skip.min(n);
        self.skip -= start;
        for i in start..n {
            if self.frames_out >= self.frames_in {
                break;
            }
            self.inst.frame(self.acc[0][i], self.acc[1][i])?;
            self.voc.frame(self.acc[2][i], self.acc[3][i])?;
            self.frames_out += 1;
        }
        Ok(())
    }

    /// Flush the tail; true when the song looks mono (nothing to split).
    fn finish(mut self) -> Result<bool, KaraokeError> {
        // push silence until every input sample came out
        let real_in = self.frames_in;
        while self.frames_out < real_in {
            for i in self.fill..N {
                self.in_l[i] = 0.0;
                self.in_r[i] = 0.0;
            }
            self.fill = N;
            let before = self.frames_in;
            self.frames_in = real_in; // emit() stops at the real length
            self.process_frame()?;
            self.frames_in = before;
        }
        let _ = self.rate;
        self.inst.finish()?;
        self.voc.finish()?;
        Ok(self.e_total > 0.0 && self.e_voice / self.e_total > 0.93)
    }
}

/// Minimal streaming 16-bit stereo WAV writer.
struct WavWriter {
    w: BufWriter<File>,
    frames: u32,
}

impl WavWriter {
    fn create(path: &Path, rate: u32) -> std::io::Result<Self> {
        let mut w = BufWriter::with_capacity(1 << 16, File::create(path)?);
        let byte_rate = rate * 4;
        w.write_all(b"RIFF")?;
        w.write_all(&0u32.to_le_bytes())?;
        w.write_all(b"WAVEfmt ")?;
        w.write_all(&16u32.to_le_bytes())?;
        w.write_all(&1u16.to_le_bytes())?; // PCM
        w.write_all(&2u16.to_le_bytes())?;
        w.write_all(&rate.to_le_bytes())?;
        w.write_all(&byte_rate.to_le_bytes())?;
        w.write_all(&4u16.to_le_bytes())?;
        w.write_all(&16u16.to_le_bytes())?;
        w.write_all(b"data")?;
        w.write_all(&0u32.to_le_bytes())?;
        Ok(WavWriter { w, frames: 0 })
    }
    fn frame(&mut self, l: f32, r: f32) -> std::io::Result<()> {
        let q = |x: f32| ((x * 32767.0).round().clamp(-32768.0, 32767.0)) as i16;
        self.w.write_all(&q(l).to_le_bytes())?;
        self.w.write_all(&q(r).to_le_bytes())?;
        self.frames += 1;
        Ok(())
    }
    fn finish(mut self) -> std::io::Result<()> {
        let data = self.frames * 4;
        self.w.flush()?;
        let f = self.w.get_mut();
        f.seek(SeekFrom::Start(4))?;
        f.write_all(&(36 + data).to_le_bytes())?;
        f.seek(SeekFrom::Start(40))?;
        f.write_all(&data.to_le_bytes())?;
        f.flush()?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write_test_wav(path: &Path, rate: u32, secs: f32, f: impl Fn(f32) -> (f32, f32)) {
        let mut w = WavWriter::create(path, rate).unwrap();
        let n = (rate as f32 * secs) as usize;
        for i in 0..n {
            let (l, r) = f(i as f32 / rate as f32);
            w.frame(l, r).unwrap();
        }
        w.finish().unwrap();
    }

    fn read_wav(path: &Path) -> Vec<(f32, f32)> {
        let b = fs::read(path).unwrap();
        b[44..]
            .chunks_exact(4)
            .map(|c| {
                (
                    i16::from_le_bytes([c[0], c[1]]) as f32 / 32767.0,
                    i16::from_le_bytes([c[2], c[3]]) as f32 / 32767.0,
                )
            })
            .collect()
    }

    fn tone_level(x: &[f32], rate: f32, hz: f32) -> f32 {
        // Goertzel-ish: correlate with sin/cos
        let (mut s, mut c) = (0.0f64, 0.0f64);
        for (i, v) in x.iter().enumerate() {
            let ph = 2.0 * std::f64::consts::PI * hz as f64 * i as f64 / rate as f64;
            s += *v as f64 * ph.sin();
            c += *v as f64 * ph.cos();
        }
        (2.0 * (s * s + c * c).sqrt() / x.len() as f64) as f32
    }

    #[test]
    fn centre_goes_to_voice_sides_stay() {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("in.wav");
        let rate = 44100;
        // 440 Hz in the middle ("voice"), 660 Hz only left, 1000 Hz only right, 60 Hz bass in the middle
        write_test_wav(&src, rate, 3.0, |t| {
            let v = 0.3 * (2.0 * PI * 440.0 * t).sin();
            let b = 0.2 * (2.0 * PI * 60.0 * t).sin();
            let l = 0.2 * (2.0 * PI * 660.0 * t).sin();
            let r = 0.2 * (2.0 * PI * 1000.0 * t).sin();
            (v + b + l, v + b + r)
        });
        let (i, v) = (dir.path().join("i.wav"), dir.path().join("v.wav"));
        split_file(&src, &i, &v, &mut |_| {}).unwrap();
        let inst = read_wav(&i);
        let voc = read_wav(&v);
        assert_eq!(inst.len(), (rate as f32 * 3.0) as usize);
        assert_eq!(voc.len(), inst.len());
        // skip the edges
        let mid = |x: &[(f32, f32)], left: bool| -> Vec<f32> {
            x[rate as usize / 2..rate as usize * 5 / 2].iter().map(|s| if left { s.0 } else { s.1 }).collect()
        };
        let il = mid(&inst, true);
        let vl = mid(&voc, true);
        let ir = mid(&inst, false);
        let r = rate as f32;
        assert!(tone_level(&vl, r, 440.0) > 0.25, "voice keeps the centre tone");
        assert!(tone_level(&il, r, 440.0) < 0.03, "instrumental loses the centre tone: {}", tone_level(&il, r, 440.0));
        assert!(tone_level(&il, r, 660.0) > 0.17, "left instrument stays");
        assert!(tone_level(&ir, r, 1000.0) > 0.17, "right instrument stays");
        assert!(tone_level(&il, r, 60.0) > 0.17, "bass stays");
        // the parts add up to the original
        let orig = read_wav(&src);
        let mut err = 0.0f32;
        for k in 1000..orig.len() - 1000 {
            err = err.max((inst[k].0 + voc[k].0 - orig[k].0).abs());
        }
        assert!(err < 0.002, "sum differs by {err}");
    }

    #[test]
    fn mono_song_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("in.wav");
        write_test_wav(&src, 44100, 2.0, |t| {
            let s = 0.3 * (2.0 * PI * 440.0 * t).sin() + 0.2 * (2.0 * PI * 1200.0 * t).sin();
            (s, s)
        });
        let (i, v) = (dir.path().join("i.wav"), dir.path().join("v.wav"));
        assert!(matches!(split_file(&src, &i, &v, &mut |_| {}), Err(KaraokeError::Mono)));
    }

    #[test]
    fn cache_reuses_and_prunes() {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("in.wav");
        write_test_wav(&src, 22050, 1.0, |t| ((2.0 * PI * 440.0 * t).sin() * 0.2, (2.0 * PI * 550.0 * t).sin() * 0.2));
        let cache = dir.path().join("cache");
        let a = cached_or_split(&cache, 1, 10, &src, u64::MAX, &mut |_| {}).unwrap();
        assert!(a.instrumental.exists() && a.vocals.exists());
        let mut called = false;
        cached_or_split(&cache, 1, 10, &src, u64::MAX, &mut |_| called = true).unwrap();
        assert!(!called, "second time comes from the cache");
        // a tiny cap keeps only the newest song
        let b = cached_or_split(&cache, 2, 10, &src, 1, &mut |_| {}).unwrap();
        assert!(b.instrumental.exists());
        assert!(!a.instrumental.exists());
    }
}
