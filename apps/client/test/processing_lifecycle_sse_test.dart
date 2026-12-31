import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/processing/processing_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _LifecycleSseFakeApi
    implements DestiladorApiClient, DestiladorJobEventsApi {
  _LifecycleSseFakeApi({this.failFirstSse = false});

  final JobStatus jobResponse = const JobStatus(
    jobId: 'job-life-1',
    sourceId: 'src-1',
    state: 'running',
    stage: 'transcribing',
    workDone: 1,
    workTotal: 4,
  );
  bool failFirstSse;

  int getJobCalls = 0;
  int watchCalls = 0;
  int cancelCount = 0;
  final List<String?> receivedLastEventIds = <String?>[];
  final List<StreamController<JobStatus>> controllers =
      <StreamController<JobStatus>>[];

  StreamController<JobStatus> get latestController => controllers.last;

  Future<void> disposeControllers() async {
    for (final c in controllers) {
      if (!c.isClosed) {
        await c.close();
      }
    }
  }

  @override
  Stream<JobStatus> watchJobEvents(
    String jobId, {
    String? lastEventId,
    bool follow = true,
  }) {
    watchCalls += 1;
    receivedLastEventIds.add(lastEventId);
    if (failFirstSse && watchCalls == 1) {
      return Stream<JobStatus>.error(
        const ApiException(503, 'SSE_DOWN', 'SSE indisponível'),
      );
    }
    late final StreamController<JobStatus> controller;
    controller = StreamController<JobStatus>(
      onCancel: () {
        cancelCount += 1;
      },
    );
    controllers.add(controller);
    return controller.stream;
  }

  @override
  Future<JobStatus> getJob(String jobId) async {
    getJobCalls += 1;
    return jobResponse;
  }

  @override
  Future<List<LensItem>> listLenses() async => const <LensItem>[];

  @override
  Future<JobStatus> cancelJob(String jobId) async => JobStatus(
    jobId: jobId,
    sourceId: 'src-1',
    state: 'canceled',
    stage: 'done',
  );

  @override
  Future<JobStatus> retryJob(String jobId) async => JobStatus(
    jobId: '$jobId-retry',
    sourceId: 'src-1',
    state: 'queued',
    stage: 'queued',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapProcessing(Widget child) {
  return MaterialApp(
    theme: buildDestiladorTheme(),
    home: Scaffold(body: child),
  );
}

void main() {
  group('ProcessingScreen lifecycle state machine & SSE reconnection', () {
    testWidgets(
      'backgrounding cancels SSE subscription and resuming reopens SSE with Last-Event-ID without calling getJob or scheduling pollTimer',
      (tester) async {
        final api = _LifecycleSseFakeApi();
        addTearDown(api.disposeControllers);

        await tester.pumpWidget(
          _wrapProcessing(
            ProcessingScreen(
              api: api,
              stateStore: MemoryClientStateStore(),
              jobId: 'job-life-1',
              pollInterval: const Duration(milliseconds: 100),
            ),
          ),
        );
        await tester.pump();

        expect(api.watchCalls, 1);
        expect(api.receivedLastEventIds, const <String?>[null]);
        expect(api.getJobCalls, 0);

        // Emite eventos SSE com eventId para validar persistência de Last-Event-ID.
        api.latestController.add(
          const JobStatus(
            jobId: 'job-life-1',
            sourceId: 'src-1',
            state: 'running',
            stage: 'transcribing',
            workDone: 1,
            workTotal: 4,
            eventId: '7',
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Tempo real'), findsOneWidget);

        // Avança vários pollIntervals: nunca deve agendar _pollTimer nem chamar getJob durante SSE.
        await tester.pump(const Duration(milliseconds: 350));
        expect(api.getJobCalls, 0);

        // Testa todos os estados de segundo plano que devem cancelar SSE.
        for (final bgState in const <AppLifecycleState>[
          AppLifecycleState.paused,
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.detached,
        ]) {
          final expectedCancels = api.cancelCount + 1;
          final expectedWatches = api.watchCalls + 1;

          tester.binding.handleAppLifecycleStateChanged(bgState);
          await tester.pump();
          expect(
            api.cancelCount,
            expectedCancels,
            reason: 'Expected SSE cancellation on $bgState',
          );

          // Permanece em segundo plano por vários pollIntervals: zero polling.
          await tester.pump(const Duration(milliseconds: 300));
          expect(api.getJobCalls, 0);

          // Retoma para primeiro plano: reabre SSE com Last-Event-ID sem chamar getJob.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();

          expect(api.watchCalls, expectedWatches);
          expect(api.receivedLastEventIds.last, '7');
          expect(api.getJobCalls, 0);

          // Avança vários pollIntervals após resume: zero polling em paralelo ao SSE.
          await tester.pump(const Duration(milliseconds: 350));
          expect(api.getJobCalls, 0);
        }

        // Emite novo evento com eventId atualizado e conclui o job.
        api.latestController.add(
          const JobStatus(
            jobId: 'job-life-1',
            sourceId: 'src-1',
            state: 'succeeded',
            stage: 'done',
            workDone: 4,
            workTotal: 4,
            eventId: '8',
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('job_succeeded_banner')), findsOneWidget);
        expect(api.getJobCalls, 0);
      },
    );

    testWidgets(
      'polling fallback pauses pollTimer on background and reopens SSE cleanly on resume',
      (tester) async {
        final api = _LifecycleSseFakeApi(failFirstSse: true);
        addTearDown(api.disposeControllers);

        await tester.pumpWidget(
          _wrapProcessing(
            ProcessingScreen(
              api: api,
              stateStore: MemoryClientStateStore(),
              jobId: 'job-life-1',
              pollInterval: const Duration(milliseconds: 100),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        // Falha inicial de SSE ativa fallback para polling.
        expect(api.watchCalls, 1);
        expect(api.getJobCalls, 1);
        expect(
          find.byKey(const Key('job_sse_fallback_banner')),
          findsOneWidget,
        );

        // Um ciclo de polling dispara nova chamada a getJob.
        await tester.pump(const Duration(milliseconds: 120));
        expect(api.getJobCalls, 2);

        // Background cancela _pollTimer; nenhuma nova chamada a getJob enquanto pausado.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        final callsAtPause = api.getJobCalls;
        await tester.pump(const Duration(milliseconds: 400));
        expect(api.getJobCalls, callsAtPause);

        // Resume reabre SSE pelo ponto único (_startTracking), limpa banner e não dispara getJob.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();

        expect(api.watchCalls, 2);
        expect(api.getJobCalls, callsAtPause);
        expect(find.byKey(const Key('job_sse_fallback_banner')), findsNothing);
        expect(find.text('Tempo real'), findsOneWidget);

        // Emite atualização via SSE e confirma que _pollTimer não volta a rodar.
        api.latestController.add(
          const JobStatus(
            jobId: 'job-life-1',
            sourceId: 'src-1',
            state: 'running',
            stage: 'extracting',
            workDone: 2,
            workTotal: 4,
            eventId: '12',
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(api.getJobCalls, callsAtPause);
      },
    );

    test('HttpDestiladorApiClient.watchJobEvents preserves event id, ignores keepalive comments and forwards Last-Event-ID', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final seenHeaders = <String?>[];
        server.listen((request) async {
          seenHeaders.add(request.headers.value('last-event-id'));
          request.response.headers.set('content-type', 'text/event-stream');
          request.response.write(': keepalive\n\n');
          request.response.write(
            'id: 42\n'
            'event: job_status\n'
            'data: ${jsonEncode(<String, dynamic>{'job_id': 'job-sse-id', 'source_id': 'src-1', 'state': 'succeeded', 'stage': 'done', 'work_done': 1, 'work_total': 1})}\n\n',
          );
          await request.response.close();
        });

        final client = HttpDestiladorApiClient(
          baseUrl: 'http://${server.address.address}:${server.port}',
        );
        addTearDown(client.close);

        final updates = await client
            .watchJobEvents('job-sse-id', lastEventId: '41')
            .toList();
        expect(seenHeaders, const <String?>['41']);
        expect(updates, hasLength(1));
        expect(updates.single.eventId, '42');
        expect(updates.single.state, 'succeeded');
      } finally {
        HttpOverrides.global = prevOverrides;
      }
    });
  });
}
