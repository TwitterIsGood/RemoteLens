package media

import (
	"encoding/binary"
	"testing"
	"time"
)

func TestParseAnswerAudioSSRC(t *testing.T) {
	payload, err := answerMessage(serverAnswer{
		FrameRate60: true,
		Video: ServerVideoInfo{
			SSRC:          111,
			Width:         100,
			Height:        50,
			TilesPerFrame: 4,
		},
		Audio:       &ServerAudioInfo{SSRC: 4242},
		PixelFormat: defaultServerPixelFormat,
	})
	if err != nil {
		t.Fatal(err)
	}
	reply, err := parseReply(payload)
	if err != nil {
		t.Fatal(err)
	}
	answer, isAnswer := reply.(*Answer)
	if !isAnswer {
		t.Fatalf("parseReply returned %T", reply)
	}
	if answer.SSRC != 111 {
		t.Errorf("video SSRC = %d, want 111", answer.SSRC)
	}
	if answer.AudioSSRC != 4242 {
		t.Errorf("audio SSRC = %d, want 4242", answer.AudioSSRC)
	}
}

func TestReceiverReportCarriesExpectedAudioSSRC(t *testing.T) {
	sources := map[uint32]*receptionStats{4242: {expected: true}}
	report := appendReceiverReport(nil, 7, sources, time.Now())
	if len(report) != 8+24 {
		t.Fatalf("report is %d bytes, want 32", len(report))
	}
	if count := report[0] & 0x1f; count != 1 {
		t.Errorf("report block count = %d, want 1", count)
	}
	if ssrc := binary.BigEndian.Uint32(report[8:]); ssrc != 4242 {
		t.Errorf("report block SSRC = %d, want 4242", ssrc)
	}
	if lost := binary.BigEndian.Uint32(report[12:]) & 0xffffff; lost != 0 {
		t.Errorf("fraction lost = %d, want 0", lost)
	}
}
