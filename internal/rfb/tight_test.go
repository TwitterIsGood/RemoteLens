package rfb

import (
	"bytes"
	"compress/zlib"
	"encoding/binary"
	"net"
	"testing"

	"github.com/nekohasekai/open-screen-sharing/internal/bgra"
)

func newTightStream(t *testing.T, data []byte) *stream {
	t.Helper()
	server, client := net.Pipe()
	go func() {
		_, _ = server.Write(data)
		_ = server.Close()
	}()
	return newStream(client)
}

func tightTestImage() *bgra.Image {
	return bgra.New(2, 2)
}

func checkPixel(t *testing.T, framebuffer *bgra.Image, x, y int, expect uint32) {
	t.Helper()
	actual := binary.LittleEndian.Uint32(framebuffer.Pix[framebuffer.Offset(x, y):])
	if actual != expect {
		t.Fatalf("pixel (%d,%d) = %08x, want %08x", x, y, actual, expect)
	}
}

func TestTightFill(t *testing.T) {
	var data bytes.Buffer
	data.WriteByte(0x80)
	data.Write([]byte{1, 2, 3})
	framebuffer := tightTestImage()
	decoder := &decoders{}
	err := decoder.decode(newTightStream(t, data.Bytes()), framebuffer, Rectangle{Width: 2, Height: 2, Encoding: EncodingTight})
	if err != nil {
		t.Fatal(err)
	}
	for y := 0; y < 2; y++ {
		for x := 0; x < 2; x++ {
			checkPixel(t, framebuffer, x, y, 0xff010203)
		}
	}
}

func TestTightCopyAcrossStreams(t *testing.T) {
	var compressed bytes.Buffer
	writer := zlib.NewWriter(&compressed)
	first := make([]byte, 24)
	for index := range first {
		first[index] = byte(index + 1)
	}
	if _, err := writer.Write(first); err != nil {
		t.Fatal(err)
	}
	if err := writer.Flush(); err != nil {
		t.Fatal(err)
	}
	firstPayload := append([]byte(nil), compressed.Bytes()...)
	second := make([]byte, 24)
	for index := range second {
		second[index] = byte(index + 101)
	}
	if _, err := writer.Write(second); err != nil {
		t.Fatal(err)
	}
	if err := writer.Flush(); err != nil {
		t.Fatal(err)
	}
	secondPayload := compressed.Bytes()[len(firstPayload):]
	var data bytes.Buffer
	data.WriteByte(0x00)
	data.Write(compactTestLength(len(firstPayload)))
	data.Write(firstPayload)
	data.WriteByte(0x00)
	data.Write(compactTestLength(len(secondPayload)))
	data.Write(secondPayload)
	reader := newTightStream(t, data.Bytes())
	decoder := &decoders{}
	framebuffer := bgra.New(4, 2)
	if err := decoder.decode(reader, framebuffer, Rectangle{Width: 4, Height: 2, Encoding: EncodingTight}); err != nil {
		t.Fatal(err)
	}
	checkPixel(t, framebuffer, 0, 0, 0xff010203)
	checkPixel(t, framebuffer, 3, 0, 0xff0a0b0c)
	checkPixel(t, framebuffer, 0, 1, 0xff0d0e0f)
	if err := decoder.decode(reader, framebuffer, Rectangle{Width: 4, Height: 2, Encoding: EncodingTight}); err != nil {
		t.Fatal(err)
	}
	checkPixel(t, framebuffer, 0, 0, 0xff656667)
	checkPixel(t, framebuffer, 3, 1, 0xff7a7b7c)
}

func TestTightStreamReset(t *testing.T) {
	var first bytes.Buffer
	writer := zlib.NewWriter(&first)
	if _, err := writer.Write(make([]byte, 24)); err != nil {
		t.Fatal(err)
	}
	if err := writer.Flush(); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	var data bytes.Buffer
	data.WriteByte(0x00)
	data.Write(compactTestLength(first.Len()))
	data.Write(first.Bytes())
	t.Logf("payload %d bytes: %x", first.Len(), first.Bytes())
	data.WriteByte(0x01)
	data.Write(compactTestLength(first.Len()))
	data.Write(first.Bytes())
	decoder := &decoders{}
	framebuffer := bgra.New(4, 2)
	reader := newTightStream(t, data.Bytes())
	if err := decoder.decode(reader, framebuffer, Rectangle{Width: 4, Height: 2, Encoding: EncodingTight}); err != nil {
		t.Fatal(err)
	}
	if err := decoder.decode(reader, framebuffer, Rectangle{Width: 4, Height: 2, Encoding: EncodingTight}); err != nil {
		t.Fatal(err)
	}
}

func compactTestLength(length int) []byte {
	var out []byte
	for {
		part := byte(length & 0x7f)
		length >>= 7
		if length != 0 {
			out = append(out, part|0x80)
		} else {
			out = append(out, part)
			return out
		}
	}
}

func TestTightPaletteMono(t *testing.T) {
	var data bytes.Buffer
	data.WriteByte(0x40)
	data.WriteByte(0x01)
	data.WriteByte(0x01)
	data.Write([]byte{10, 20, 30, 40, 50, 60})
	data.Write([]byte{0x80, 0xc0})
	decoder := &decoders{}
	framebuffer := tightTestImage()
	err := decoder.decode(newTightStream(t, data.Bytes()), framebuffer, Rectangle{Width: 2, Height: 2, Encoding: EncodingTight})
	if err != nil {
		t.Fatal(err)
	}
	checkPixel(t, framebuffer, 0, 0, 0xff28323c)
	checkPixel(t, framebuffer, 1, 0, 0xff0a141e)
	checkPixel(t, framebuffer, 0, 1, 0xff28323c)
	checkPixel(t, framebuffer, 1, 1, 0xff28323c)
}

func TestTightGradient(t *testing.T) {
	var data bytes.Buffer
	data.WriteByte(0x40)
	data.WriteByte(0x02)
	data.Write([]byte{10, 20, 30, 10, 20, 30})
	decoder := &decoders{}
	framebuffer := bgra.New(1, 2)
	err := decoder.decode(newTightStream(t, data.Bytes()), framebuffer, Rectangle{Width: 1, Height: 2, Encoding: EncodingTight})
	if err != nil {
		t.Fatal(err)
	}
	checkPixel(t, framebuffer, 0, 0, 0xff0a141e)
	checkPixel(t, framebuffer, 0, 1, 0xff14283c)
}

func TestTightUncompressedCopy(t *testing.T) {
	var data bytes.Buffer
	data.WriteByte(0x00)
	data.Write([]byte{1, 2, 3})
	decoder := &decoders{}
	framebuffer := bgra.New(1, 1)
	err := decoder.decode(newTightStream(t, data.Bytes()), framebuffer, Rectangle{Width: 1, Height: 1, Encoding: EncodingTight})
	if err != nil {
		t.Fatal(err)
	}
	checkPixel(t, framebuffer, 0, 0, 0xff010203)
}
