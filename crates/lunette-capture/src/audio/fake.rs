//! Scripted project backend and recorded ownership commands for hardware-free tests.

use std::{collections::VecDeque, sync::Arc};

use lunette_compositor::protocol::{
    AudioAttributionReply, AudioAttributionRequest, ProcessObservation,
};
use parking_lot::Mutex;

use crate::audio::{
    AudioBackend, AudioBackendEvent, AudioError, AudioProcessCandidate, CaptureId, Source,
};

#[derive(Clone, Debug)]
pub enum RecordedAudioCommand {
    Start(CaptureId, Source),
    Stop(CaptureId),
    Observation(AudioProcessCandidate, ProcessObservation),
    Reply(AudioAttributionReply),
    ProcessStatus(
        lunette_compositor::protocol::ProcessId,
        crate::audio::ProcessCaptureStatus,
    ),
    Shutdown,
}

#[derive(Clone, Default)]
pub struct RecordingAudioControl {
    shared: Arc<Mutex<RecordingState>>,
}

pub struct RecordingAudioBackend {
    control: RecordingAudioControl,
}

impl RecordingAudioBackend {
    pub fn new() -> (Self, RecordingAudioControl) {
        let control = RecordingAudioControl::default();
        (
            Self {
                control: control.clone(),
            },
            control,
        )
    }
}

impl RecordingAudioControl {
    pub fn push_event(&self, event: AudioBackendEvent) {
        self.shared.lock().events.push_back(event);
    }
    pub fn push_candidate(&self, candidate: AudioProcessCandidate) {
        self.shared.lock().candidates.push(candidate);
    }
    pub fn push_request(&self, request: AudioAttributionRequest) {
        self.shared.lock().requests.push(request);
    }
    pub fn fail_next_start(&self, error: AudioError) {
        self.shared.lock().start_error = Some(error);
    }
    pub fn commands(&self) -> Vec<RecordedAudioCommand> {
        self.shared.lock().commands.clone()
    }
}

impl AudioBackend for RecordingAudioBackend {
    fn start(&mut self, id: CaptureId, source: Source) -> Result<(), AudioError> {
        let mut shared = self.control.shared.lock();
        if let Some(error) = shared.start_error.take() {
            return Err(error);
        }
        shared
            .commands
            .push(RecordedAudioCommand::Start(id, source));
        Ok(())
    }
    fn stop(&mut self, id: CaptureId) {
        self.control
            .shared
            .lock()
            .commands
            .push(RecordedAudioCommand::Stop(id));
    }
    fn poll(&mut self) -> Vec<AudioBackendEvent> {
        self.control.shared.lock().events.drain(..).collect()
    }
    fn take_process_candidates(&mut self) -> Vec<AudioProcessCandidate> {
        std::mem::take(&mut self.control.shared.lock().candidates)
    }
    fn observe_process(
        &mut self,
        candidate: AudioProcessCandidate,
        observation: ProcessObservation,
    ) -> Result<(), AudioError> {
        self.control
            .shared
            .lock()
            .commands
            .push(RecordedAudioCommand::Observation(candidate, observation));
        Ok(())
    }
    fn take_attribution_requests(&mut self) -> Vec<AudioAttributionRequest> {
        std::mem::take(&mut self.control.shared.lock().requests)
    }
    fn attribution_reply(&mut self, reply: AudioAttributionReply) -> Result<(), AudioError> {
        self.control
            .shared
            .lock()
            .commands
            .push(RecordedAudioCommand::Reply(reply));
        Ok(())
    }
    fn set_process_status(
        &mut self,
        process: lunette_compositor::protocol::ProcessId,
        status: crate::audio::ProcessCaptureStatus,
    ) -> Result<(), AudioError> {
        self.control
            .shared
            .lock()
            .commands
            .push(RecordedAudioCommand::ProcessStatus(process, status));
        Ok(())
    }
    fn shutdown(&mut self) {
        self.control
            .shared
            .lock()
            .commands
            .push(RecordedAudioCommand::Shutdown);
    }
}

#[derive(Default)]
struct RecordingState {
    commands: Vec<RecordedAudioCommand>,
    events: VecDeque<AudioBackendEvent>,
    candidates: Vec<AudioProcessCandidate>,
    requests: Vec<AudioAttributionRequest>,
    start_error: Option<AudioError>,
}
