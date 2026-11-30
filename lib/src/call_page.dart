import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:livekit_client/livekit_client.dart';

import 'client.dart';
import 'config.dart';
import 'mediasoup_session.dart';

/// A ready-made call screen.
///
/// Supply only the configuration, room name and display name. The widget
/// requests a token, connects to LiveKit, publishes camera/microphone, and
/// renders all participants.
class RtcCallPage extends StatefulWidget {
  const RtcCallPage({
    required this.config,
    required this.roomName,
    required this.displayName,
    this.participantIdentity,
    this.role = 'host',
    this.roomType = 'default',
    this.publishCamera = true,
    this.publishMicrophone = true,
    this.expectedSize = 2,
    this.title = 'RTC call',
    this.onDisconnected,
    this.tokenProvider,
    this.roomOptions = const RoomOptions(adaptiveStream: true, dynacast: true),
    super.key,
  });

  final RtcConfiguration config;
  final String roomName;
  final String displayName;
  final String? participantIdentity;
  final String role;
  final String roomType;
  final bool publishCamera;
  final bool publishMicrophone;

  /// Hints the control plane which media plane to use. Values above the
  /// backend threshold (50) select mediasoup; smaller values select LiveKit.
  final int expectedSize;
  final String title;
  final VoidCallback? onDisconnected;
  final RtcTokenProvider? tokenProvider;
  final RoomOptions roomOptions;

  @override
  State<RtcCallPage> createState() => _RtcCallPageState();
}

class _RtcCallPageState extends State<RtcCallPage> {
  late final RtcClient _client;
  RtcCallSession? _session;
  bool _busy = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _client = RtcClient(
      widget.config,
      tokenProvider: widget.tokenProvider,
      roomOptions: widget.roomOptions,
    );
    _connect();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await _client.connect(
        roomName: widget.roomName,
        participantName: widget.displayName,
        expectedSize: widget.expectedSize,
        participantIdentity: widget.participantIdentity,
        role: widget.role,
        roomType: widget.roomType,
        publishCamera: widget.publishCamera,
        publishMicrophone: widget.publishMicrophone,
      );
      if (!mounted) {
        unawaited(session.close());
        return;
      }
      final lk = session.livekit;
      if (lk != null) {
        lk.listener.on<RoomDisconnectedEvent>((_) {
          widget.onDisconnected?.call();
          if (mounted) Navigator.of(context).maybePop();
        });
      }
      setState(() {
        _session = session;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _busy = false;
      });
    }
  }

  Future<void> _leave() async {
    final session = _session;
    if (session != null) await session.close();
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  void dispose() {
    unawaited(_session?.close() ?? Future<void>.value());
    _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          session == null ? widget.title : 'Room: ${session.roomName}',
        ),
        actions: [
          if (session != null)
            IconButton(
              onPressed: _leave,
              icon: const Icon(Icons.call_end),
              tooltip: 'Leave call',
            ),
        ],
      ),
      body: _buildBody(session),
    );
  }

  Widget _buildBody(RtcCallSession? session) {
    if (_busy) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.red, size: 48),
              const SizedBox(height: 12),
              Text(
                'Could not join the call',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(_error.toString(), textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _connect, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }
    if (session == null) {
      return const Center(child: Text('Not connected.'));
    }
    final lk = session.livekit;
    if (lk != null) return _RtcCallView(session: lk);
    final ms = session.mediasoup;
    if (ms != null) return _MsCallView(session: ms);
    return const Center(child: Text('Not connected.'));
  }
}

class _RtcCallView extends StatefulWidget {
  const _RtcCallView({required this.session});

  final RtcSession session;

  @override
  State<_RtcCallView> createState() => _RtcCallViewState();
}

class _RtcCallViewState extends State<_RtcCallView> {
  late final VoidCallback _roomListener;

  @override
  void initState() {
    super.initState();
    _roomListener = () {
      if (mounted) setState(() {});
    };
    widget.session.room.addListener(_roomListener);
  }

  @override
  void dispose() {
    widget.session.room.removeListener(_roomListener);
    super.dispose();
  }

  List<dynamic> get _participants {
    final list = <dynamic>[];
    final local = widget.session.room.localParticipant;
    if (local != null) list.add(local);
    list.addAll(widget.session.room.remoteParticipants.values);
    return list;
  }

  TrackPublication? _publication(
    dynamic participant,
    TrackSource source, {
    bool audio = false,
  }) {
    final publications = audio
        ? participant.audioTrackPublications
        : participant.videoTrackPublications;
    for (final publication in publications) {
      if (publication.source == source) return publication;
    }
    return null;
  }

  Future<void> _toggleLocalTrack(
    TrackSource source, {
    required bool audio,
  }) async {
    final local = widget.session.room.localParticipant;
    if (local == null) return;
    final publication = _publication(local, source, audio: audio);
    if (publication is! LocalTrackPublication) return;
    if (publication.muted) {
      await publication.unmute();
    } else {
      await publication.mute();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final participants = _participants;
    return Scaffold(
      body: GridView.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
        ),
        padding: const EdgeInsets.all(8),
        itemCount: participants.length,
        itemBuilder: (context, index) {
          final participant = participants[index];
          return RtcParticipantTile(
            key: ValueKey(participant.identity),
            participant: participant,
            video: _publication(participant, TrackSource.camera),
            audio: _publication(
              participant,
              TrackSource.microphone,
              audio: true,
            ),
          );
        },
      ),
      bottomNavigationBar: BottomAppBar(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                onPressed: () =>
                    _toggleLocalTrack(TrackSource.microphone, audio: true),
                icon: const Icon(Icons.mic),
                tooltip: 'Toggle microphone',
              ),
              IconButton(
                onPressed: () =>
                    _toggleLocalTrack(TrackSource.camera, audio: false),
                icon: const Icon(Icons.videocam),
                tooltip: 'Toggle camera',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MsCallView extends StatefulWidget {
  const _MsCallView({required this.session});

  final RtcMediasoupSession session;

  @override
  State<_MsCallView> createState() => _MsCallViewState();
}

class _MsCallViewState extends State<_MsCallView> {
  final Map<String, RTCVideoRenderer> _renderers =
      <String, RTCVideoRenderer>{};

  RTCVideoRenderer _rendererFor(MsRemoteTrack track) {
    final renderer = _renderers.putIfAbsent(track.id, () {
      final r = RTCVideoRenderer();
      unawaited(r.initialize());
      return r;
    });
    final stream = track.stream;
    if (stream != null) renderer.srcObject = stream;
    return renderer;
  }

  @override
  void dispose() {
    for (final renderer in _renderers.values) {
      unawaited(renderer.dispose());
    }
    _renderers.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.session.revision,
      builder: (context, value, child) {
        final tracks = widget.session.remoteTracks
            .where((t) => t.kind == 'video')
            .toList();
        return Scaffold(
          body: tracks.isEmpty
              ? const Center(child: Text('Waiting for participants…'))
              : GridView.builder(
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  padding: const EdgeInsets.all(8),
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (track.stream != null)
                            RTCVideoView(_rendererFor(track))
                          else
                            const Center(
                              child: Icon(Icons.person,
                                  color: Colors.white54, size: 48),
                            ),
                          Positioned(
                            left: 8,
                            bottom: 8,
                            child: Container(
                              color: Colors.black54,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: Text(
                                track.peerName,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
          bottomNavigationBar: BottomAppBar(
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    onPressed: widget.session.toggleAudio,
                    icon: const Icon(Icons.mic),
                    tooltip: 'Toggle microphone',
                  ),
                  IconButton(
                    onPressed: widget.session.toggleVideo,
                    icon: const Icon(Icons.videocam),
                    tooltip: 'Toggle camera',
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Renders one participant's camera track and name.
class RtcParticipantTile extends StatefulWidget {
  const RtcParticipantTile({
    required this.participant,
    required this.video,
    required this.audio,
    super.key,
  });

  final dynamic participant;
  final TrackPublication? video;
  final TrackPublication? audio;

  @override
  State<RtcParticipantTile> createState() => _RtcParticipantTileState();
}

class _RtcParticipantTileState extends State<RtcParticipantTile> {
  late final VoidCallback _listener;

  @override
  void initState() {
    super.initState();
    _listener = () {
      if (mounted) setState(() {});
    };
    widget.participant.addListener(_listener);
  }

  @override
  void dispose() {
    widget.participant.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final publication = widget.video;
    final track = publication?.track;
    final name = (widget.participant.name as String?)?.isNotEmpty ?? false
        ? widget.participant.name as String
        : widget.participant.identity as String;
    final muted = widget.audio?.muted ?? true;

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (track is VideoTrack &&
                publication != null &&
                !publication.muted)
              VideoTrackRenderer(track, renderMode: VideoRenderMode.auto)
            else
              const Center(
                child: Icon(Icons.person, color: Colors.white54, size: 48),
              ),
            Positioned(
              left: 8,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                color: Colors.black54,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      muted ? Icons.mic_off : Icons.mic,
                      color: Colors.white,
                      size: 14,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
