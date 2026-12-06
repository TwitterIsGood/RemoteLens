package rfb

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/jpeg"

	"github.com/nekohasekai/open-screen-sharing/internal/bgra"
	"github.com/nekohasekai/open-screen-sharing/internal/rfb/mvs"
	E "github.com/sagernet/sing/common/exceptions"
)

const (
	maximumCompressedRectangle = 128 << 20
	maximumInflatedRectangle   = 512 << 20
)

type decoders struct {
	zlib      zlibStream
	zrle      zlibStream
	halftone  zlibStream
	gray      zlibStream
	thousands zlibStream
	tight     [4]zlibStream
	mvs       *mvs.Decoder
	payload   []byte
	tile      []byte
}

func (d *decoders) resetMVS(width, height int) {
	if d.mvs == nil {
		d.mvs = mvs.NewDecoder()
	}
	d.mvs.Reset(width, height)
}

func (d *decoders) readPayload(input *stream) ([]byte, error) {
	length, err := input.u32()
	if err != nil {
		return nil, err
	}
	if length > maximumCompressedRectangle {
		return nil, E.New("rfb: compressed payload of ", length, " bytes is over the ", maximumCompressedRectangle, "-byte limit")
	}
	if cap(d.payload) < int(length) {
		d.payload = make([]byte, length)
	}
	payload := d.payload[:length]
	return payload, input.readFull(payload)
}

func (d *decoders) decode(input *stream, framebuffer *bgra.Image, rectangle Rectangle) error {
	x, y, width, height := rectangle.X, rectangle.Y, rectangle.Width, rectangle.Height
	switch rectangle.Encoding {
	case EncodingRaw:
		return decodeRaw(input, framebuffer, x, y, width, height)
	case EncodingCopyRect:
		source, err := input.u32()
		if err != nil {
			return err
		}
		framebuffer.Copy(image.Pt(x, y), framebuffer, image.Rect(int(source>>16), int(source&0xffff), int(source>>16)+width, int(source&0xffff)+height))
		return nil
	case EncodingHextile:
		return d.decodeHextile(input, framebuffer, x, y, width, height)
	case EncodingTight:
		return d.decodeTight(input, framebuffer, x, y, width, height)
	case EncodingZlib, EncodingAppleHalftone, EncodingAppleGray, EncodingAppleThousands:
		payload, err := d.readPayload(input)
		if err != nil {
			return err
		}
		var zlib *zlibStream
		var rowBytes int
		switch rectangle.Encoding {
		case EncodingZlib:
			zlib, rowBytes = &d.zlib, width*4
		case EncodingAppleHalftone:
			zlib, rowBytes = &d.halftone, (width+7)/8
		case EncodingAppleGray:
			zlib, rowBytes = &d.gray, (width+1)/2
		default:
			zlib, rowBytes = &d.thousands, width*2
		}
		data, err := zlib.inflate(payload, rowBytes*height)
		if err != nil {
			return err
		}
		if len(data) != rowBytes*height {
			return E.New("rfb: inflated ", len(data), " bytes, want ", rowBytes*height)
		}
		switch rectangle.Encoding {
		case EncodingZlib:
			blitPixels(framebuffer, x, y, width, height, data)
		case EncodingAppleHalftone:
			blitHalftone(framebuffer, x, y, width, height, data, rowBytes)
		case EncodingAppleGray:
			blitGray(framebuffer, x, y, width, height, data, rowBytes)
		default:
			blitThousands(framebuffer, x, y, width, height, data)
		}
		return nil
	case EncodingZRLE:
		payload, err := d.readPayload(input)
		if err != nil {
			return err
		}
		data, err := d.zrle.inflate(payload, maximumInflatedRectangle)
		if err != nil {
			return err
		}
		return d.decodeZRLE(framebuffer, x, y, width, height, data)
	case EncodingMVS:
		payload, err := d.readPayload(input)
		if err != nil {
			return err
		}
		return d.mvs.Decode(payload, x, y, width, height, framebuffer)
	default:
		return E.New("rfb: not a pixel encoding")
	}
}

func decodeRaw(input *stream, framebuffer *bgra.Image, x, y, width, height int) error {
	if image.Rect(x, y, x+width, y+height).In(framebuffer.Bounds()) {
		for line := 0; line < height; line++ {
			offset := (y+line)*framebuffer.Stride + x*4
			row := framebuffer.Pix[offset : offset+width*4]
			err := input.readFull(row)
			if err != nil {
				return err
			}
			for i := 3; i < len(row); i += 4 {
				row[i] = 0xff
			}
		}
		return nil
	}
	data, err := input.bytes(width * height * 4)
	if err != nil {
		return err
	}
	blitPixels(framebuffer, x, y, width, height, data)
	return nil
}

func blitPixels(framebuffer *bgra.Image, x, y, width, height int, data []byte) {
	clipped := image.Rect(x, y, x+width, y+height).Intersect(framebuffer.Bounds())
	clippedX, clippedY, clippedWidth, clippedHeight := clipped.Min.X, clipped.Min.Y, clipped.Dx(), clipped.Dy()
	for line := 0; line < clippedHeight; line++ {
		sourceOffset := ((clippedY-y+line)*width + clippedX - x) * 4
		source := data[sourceOffset : sourceOffset+clippedWidth*4]
		targetOffset := (clippedY+line)*framebuffer.Stride + clippedX*4
		target := framebuffer.Pix[targetOffset : targetOffset+clippedWidth*4]
		copy(target, source)
		for i := 3; i < len(target); i += 4 {
			target[i] = 0xff
		}
	}
}

func setPixel(framebuffer *bgra.Image, x, y int, pixel uint32) {
	if x < 0 || y < 0 || x >= framebuffer.Width || y >= framebuffer.Height {
		return
	}
	binary.LittleEndian.PutUint32(framebuffer.Pix[y*framebuffer.Stride+x*4:], pixel)
}

func grayPixel(value uint32) uint32 {
	return 0xff000000 | value<<16 | value<<8 | value
}

func blitHalftone(framebuffer *bgra.Image, x, y, width, height int, data []byte, rowBytes int) {
	for line := 0; line < height; line++ {
		row := data[line*rowBytes:]
		for column := 0; column < width; column++ {
			var value uint32
			if row[column/8]&(0x80>>(column%8)) != 0 {
				value = 0xff
			}
			setPixel(framebuffer, x+column, y+line, grayPixel(value))
		}
	}
}

func blitGray(framebuffer *bgra.Image, x, y, width, height int, data []byte, rowBytes int) {
	for line := 0; line < height; line++ {
		row := data[line*rowBytes:]
		for column := 0; column < width; column++ {
			nibble := uint32(row[column/2] >> 4)
			if column%2 == 1 {
				nibble = uint32(row[column/2] & 0x0f)
			}
			value := nibble * 16
			if nibble == 15 {
				value = 0xff
			}
			setPixel(framebuffer, x+column, y+line, grayPixel(value))
		}
	}
}

func expandFive(value uint32) uint32 {
	return value<<3 | value>>2
}

func blitThousands(framebuffer *bgra.Image, x, y, width, height int, data []byte) {
	for line := 0; line < height; line++ {
		for column := 0; column < width; column++ {
			value := uint32(binary.BigEndian.Uint16(data[(line*width+column)*2:]))
			red := expandFive(value >> 10 & 0x1f)
			green := expandFive(value >> 5 & 0x1f)
			blue := expandFive(value & 0x1f)
			setPixel(framebuffer, x+column, y+line, 0xff000000|red<<16|green<<8|blue)
		}
	}
}

const (
	hextileRaw                 = 1
	hextileBackgroundSpecified = 2
	hextileForegroundSpecified = 4
	hextileAnySubrects         = 8
	hextileSubrectsColoured    = 16
)

func (d *decoders) decodeHextile(input *stream, framebuffer *bgra.Image, x, y, width, height int) error {
	var background, foreground uint32
	for tileY := y; tileY < y+height; tileY += 16 {
		tileHeight := min(16, y+height-tileY)
		for tileX := x; tileX < x+width; tileX += 16 {
			tileWidth := min(16, x+width-tileX)
			subencoding, err := input.u8()
			if err != nil {
				return err
			}
			if subencoding&hextileRaw != 0 {
				if cap(d.tile) < 16*16*4 {
					d.tile = make([]byte, 64*64*4)
				}
				pixels := d.tile[:tileWidth*tileHeight*4]
				err = input.readFull(pixels)
				if err != nil {
					return err
				}
				blitPixels(framebuffer, tileX, tileY, tileWidth, tileHeight, pixels)
				continue
			}
			if subencoding&hextileBackgroundSpecified != 0 {
				background, err = input.u32()
				if err != nil {
					return err
				}
				background = pixelFromWire(background)
			}
			framebuffer.Fill(image.Rect(tileX, tileY, tileX+tileWidth, tileY+tileHeight), background)
			if subencoding&hextileForegroundSpecified != 0 {
				foreground, err = input.u32()
				if err != nil {
					return err
				}
				foreground = pixelFromWire(foreground)
			}
			if subencoding&hextileAnySubrects == 0 {
				continue
			}
			count, err := input.u8()
			if err != nil {
				return err
			}
			coloured := subencoding&hextileSubrectsColoured != 0
			for i := 0; i < int(count); i++ {
				color := foreground
				if coloured {
					color, err = input.u32()
					if err != nil {
						return err
					}
					color = pixelFromWire(color)
				}
				var geometry uint16
				geometry, err = input.u16()
				if err != nil {
					return err
				}
				subX, subY := int(geometry>>12), int(geometry>>8&0x0f)
				subWidth, subHeight := int(geometry>>4&0x0f)+1, int(geometry&0x0f)+1
				framebuffer.Fill(image.Rectangle{Min: image.Pt(tileX+subX, tileY+subY), Max: image.Pt(tileX+min(subX+subWidth, tileWidth), tileY+min(subY+subHeight, tileHeight))}, color)
			}
		}
	}
	return nil
}

func pixelFromWire(value uint32) uint32 {
	return (value>>24 | value>>8&0xff00 | value<<8&0xff0000) | 0xff000000
}

func (d *decoders) decodeZRLE(framebuffer *bgra.Image, x, y, width, height int, data []byte) error {
	position := 0
	take := func(length int) ([]byte, error) {
		if position+length > len(data) {
			return nil, E.New("rfb: ZRLE data ends inside a tile: ", length, " bytes needed at offset ", position, " of ", len(data))
		}
		value := data[position : position+length]
		position += length
		return value, nil
	}
	compactPixel := func() (uint32, error) {
		value, err := take(3)
		if err != nil {
			return 0, err
		}
		return 0xff000000 | uint32(value[2])<<16 | uint32(value[1])<<8 | uint32(value[0]), nil
	}
	var palette [128]uint32
	for tileY := y; tileY < y+height; tileY += 64 {
		tileHeight := min(64, y+height-tileY)
		for tileX := x; tileX < x+width; tileX += 64 {
			tileWidth := min(64, x+width-tileX)
			header, err := take(1)
			if err != nil {
				return err
			}
			subencoding := int(header[0])
			rle := subencoding&0x80 != 0
			paletteSize := subencoding & 0x7f
			for i := 0; i < paletteSize; i++ {
				palette[i], err = compactPixel()
				if err != nil {
					return err
				}
			}
			if !rle && paletteSize == 1 {
				framebuffer.Fill(image.Rect(tileX, tileY, tileX+tileWidth, tileY+tileHeight), palette[0])
				continue
			}
			count := tileWidth * tileHeight
			if cap(d.tile) < count*4 {
				d.tile = make([]byte, 64*64*4)
			}
			pixels := d.tile[:count*4]
			switch {
			case !rle && paletteSize == 0:
				for i := 0; i < count; i++ {
					var pixel uint32
					pixel, err = compactPixel()
					if err != nil {
						return err
					}
					binary.LittleEndian.PutUint32(pixels[i*4:], pixel)
				}
			case !rle:
				if paletteSize > 16 {
					return E.New("rfb: ZRLE packed palette of ", paletteSize, " colours, want at most 16")
				}
				bitsPerIndex := 4
				if paletteSize <= 2 {
					bitsPerIndex = 1
				} else if paletteSize <= 4 {
					bitsPerIndex = 2
				}
				rowBytes := (tileWidth*bitsPerIndex + 7) / 8
				var packed []byte
				packed, err = take(rowBytes * tileHeight)
				if err != nil {
					return err
				}
				mask := byte(1<<bitsPerIndex - 1)
				for line := 0; line < tileHeight; line++ {
					row := packed[line*rowBytes:]
					for column := 0; column < tileWidth; column++ {
						bit := column * bitsPerIndex
						index := row[bit/8] >> (8 - bitsPerIndex - bit%8) & mask
						binary.LittleEndian.PutUint32(pixels[(line*tileWidth+column)*4:], palette[index])
					}
				}
			default:
				filled := 0
				for filled < count {
					var pixel uint32
					run := 1
					if paletteSize == 0 {
						pixel, err = compactPixel()
						if err != nil {
							return err
						}
						run, err = zrleRunLength(take)
						if err != nil {
							return err
						}
					} else {
						var indexByte []byte
						indexByte, err = take(1)
						if err != nil {
							return err
						}
						index := int(indexByte[0] & 0x7f)
						if index >= paletteSize {
							return E.New("rfb: ZRLE palette index ", index, " is outside a palette of ", paletteSize)
						}
						pixel = palette[index]
						if indexByte[0]&0x80 != 0 {
							run, err = zrleRunLength(take)
							if err != nil {
								return err
							}
						}
					}
					if filled+run > count {
						return E.New("rfb: ZRLE run of ", run, " pixels at pixel ", filled, " passes the ", count, "-pixel tile")
					}
					for i := filled; i < filled+run; i++ {
						binary.LittleEndian.PutUint32(pixels[i*4:], pixel)
					}
					filled += run
				}
			}
			blitPixelsWithAlpha(framebuffer, tileX, tileY, tileWidth, tileHeight, pixels)
		}
	}
	if position != len(data) {
		return E.New("rfb: ", len(data)-position, " bytes left after the ZRLE tiles")
	}
	return nil
}

func zrleRunLength(take func(int) ([]byte, error)) (int, error) {
	run := 1
	for {
		value, err := take(1)
		if err != nil {
			return 0, err
		}
		run += int(value[0])
		if value[0] != 255 {
			return run, nil
		}
		if run > 64*64 {
			return 0, E.New("rfb: ZRLE run of at least ", run, " pixels passes a 64x64 tile")
		}
	}
}

func blitPixelsWithAlpha(framebuffer *bgra.Image, x, y, width, height int, data []byte) {
	clipped := image.Rect(x, y, x+width, y+height).Intersect(framebuffer.Bounds())
	clippedX, clippedY, clippedWidth, clippedHeight := clipped.Min.X, clipped.Min.Y, clipped.Dx(), clipped.Dy()
	for line := 0; line < clippedHeight; line++ {
		sourceOffset := ((clippedY-y+line)*width + clippedX - x) * 4
		targetOffset := (clippedY+line)*framebuffer.Stride + clippedX*4
		copy(framebuffer.Pix[targetOffset:targetOffset+clippedWidth*4], data[sourceOffset:sourceOffset+clippedWidth*4])
	}
}

const (
	tightFill              = 0x08
	tightJPEG              = 0x09
	tightCopyWithoutZlib   = 0x0a
	tightFilterWithoutZlib = 0x0e
)

func (d *decoders) decodeTight(input *stream, framebuffer *bgra.Image, x, y, width, height int) error {
	control, err := input.u8()
	if err != nil {
		return err
	}
	for index := range d.tight {
		if control&(1<<index) != 0 {
			d.tight[index].reset()
		}
	}
	kind := control >> 4
	if kind&0x08 != 0 {
		switch kind {
		case tightFill:
			var pixel [3]byte
			err = input.readFull(pixel[:])
			if err != nil {
				return err
			}
			fillTight(framebuffer, x, y, width, height, pixel[0], pixel[1], pixel[2])
			return nil
		case tightJPEG:
			return d.decodeTightJPEG(input, framebuffer, x, y, width, height)
		case tightCopyWithoutZlib:
			return d.decodeTightFilter(input, framebuffer, x, y, width, height, 0, 0, false)
		case tightFilterWithoutZlib:
			filter, err := input.u8()
			if err != nil {
				return err
			}
			return d.decodeTightFilter(input, framebuffer, x, y, width, height, int(filter), 0, false)
		default:
			return E.New("rfb: unsupported tight compression control ", control)
		}
	}
	filter := 0
	if control&0x40 != 0 {
		value, err := input.u8()
		if err != nil {
			return err
		}
		filter = int(value)
	}
	return d.decodeTightFilter(input, framebuffer, x, y, width, height, filter, int(control>>4)&0x3, true)
}

func (d *decoders) decodeTightFilter(input *stream, framebuffer *bgra.Image, x, y, width, height, filter, streamID int, compressed bool) error {
	switch filter {
	case 0:
		size := width * height * 3
		data, err := d.readTight(input, streamID, size, compressed)
		if err != nil {
			return err
		}
		blitTightCopy(framebuffer, x, y, width, height, data)
		return nil
	case 1:
		count, err := input.u8()
		if err != nil {
			return err
		}
		colors := int(count) + 1
		palette := make([]byte, colors*3)
		err = input.readFull(palette)
		if err != nil {
			return err
		}
		bits := 8
		if colors <= 2 {
			bits = 1
		}
		rowSize := (width*bits + 7) / 8
		data, err := d.readTight(input, streamID, rowSize*height, compressed)
		if err != nil {
			return err
		}
		blitTightPalette(framebuffer, x, y, width, height, data, palette, colors, rowSize)
		return nil
	case 2:
		size := width * height * 3
		data, err := d.readTight(input, streamID, size, compressed)
		if err != nil {
			return err
		}
		blitTightGradient(framebuffer, x, y, width, height, data)
		return nil
	default:
		return E.New("rfb: unsupported tight filter ", filter)
	}
}

func (d *decoders) readTight(input *stream, streamID, size int, compressed bool) ([]byte, error) {
	if size == 0 {
		return nil, nil
	}
	if !compressed || size < 12 {
		if cap(d.payload) < size {
			d.payload = make([]byte, max(size, 64*1024))
		}
		data := d.payload[:size]
		return data, input.readFull(data)
	}
	length, err := tightLength(input)
	if err != nil {
		return nil, err
	}
	if length > maximumCompressedRectangle {
		return nil, E.New("rfb: tight payload of ", length, " bytes is over the ", maximumCompressedRectangle, "-byte limit")
	}
	if cap(d.payload) < length {
		d.payload = make([]byte, length)
	}
	payload := d.payload[:length]
	err = input.readFull(payload)
	if err != nil {
		return nil, err
	}
	data, err := d.tight[streamID].inflate(payload, size)
	if err != nil {
		return nil, err
	}
	if len(data) != size {
		return nil, E.New("rfb: tight inflated ", len(data), " bytes, want ", size)
	}
	return data, nil
}

func tightLength(input *stream) (int, error) {
	value := 0
	for index := 0; ; index++ {
		octet, err := input.u8()
		if err != nil {
			return 0, err
		}
		if index == 2 {
			value |= int(octet) << 14
			return value, nil
		}
		value |= int(octet&0x7f) << (7 * index)
		if octet&0x80 == 0 {
			return value, nil
		}
	}
}

func tightPixel(red, green, blue byte) uint32 {
	return 0xff000000 | uint32(red)<<16 | uint32(green)<<8 | uint32(blue)
}

func fillTight(framebuffer *bgra.Image, x, y, width, height int, red, green, blue byte) {
	pixel := tightPixel(red, green, blue)
	clipped := image.Rect(x, y, x+width, y+height).Intersect(framebuffer.Bounds())
	for line := clipped.Min.Y; line < clipped.Max.Y; line++ {
		for column := clipped.Min.X; column < clipped.Max.X; column++ {
			setPixel(framebuffer, column, line, pixel)
		}
	}
}

func blitTightCopy(framebuffer *bgra.Image, x, y, width, height int, data []byte) {
	clipped := image.Rect(x, y, x+width, y+height).Intersect(framebuffer.Bounds())
	if clipped.Empty() {
		return
	}
	for line := 0; line < clipped.Dy(); line++ {
		source := ((clipped.Min.Y-y+line)*width + clipped.Min.X - x) * 3
		for column := 0; column < clipped.Dx(); column++ {
			pixel := data[source+column*3:]
			setPixel(framebuffer, clipped.Min.X+column, clipped.Min.Y+line, tightPixel(pixel[0], pixel[1], pixel[2]))
		}
	}
}

func blitTightPalette(framebuffer *bgra.Image, x, y, width, height int, data, palette []byte, colors, rowSize int) {
	for line := 0; line < height; line++ {
		row := data[line*rowSize:]
		for column := 0; column < width; column++ {
			var index int
			if colors <= 2 {
				index = int(row[column/8]>>(7-uint(column%8))) & 1
			} else {
				index = int(row[column])
			}
			if index >= colors {
				index = 0
			}
			entry := palette[index*3:]
			setPixel(framebuffer, x+column, y+line, tightPixel(entry[0], entry[1], entry[2]))
		}
	}
}

func blitTightGradient(framebuffer *bgra.Image, x, y, width, height int, data []byte) {
	previous := make([]int, width*3)
	current := make([]int, width*3)
	for row := 0; row < height; row++ {
		var left [3]int
		for column := 0; column < width; column++ {
			for channel := 0; channel < 3; channel++ {
				prediction := left[channel]
				if row > 0 {
					prediction += previous[column*3+channel]
					if column > 0 {
						prediction -= previous[(column-1)*3+channel]
					}
					prediction = min(max(prediction, 0), 0xff)
				}
				value := (int(data[(row*width+column)*3+channel]) + prediction) & 0xff
				current[column*3+channel] = value
				left[channel] = value
			}
			offset := column * 3
			setPixel(framebuffer, x+column, y+row, tightPixel(byte(current[offset]), byte(current[offset+1]), byte(current[offset+2])))
		}
		previous, current = current, previous
	}
}

func (d *decoders) decodeTightJPEG(input *stream, framebuffer *bgra.Image, x, y, width, height int) error {
	length, err := tightLength(input)
	if err != nil {
		return err
	}
	if length > maximumCompressedRectangle {
		return E.New("rfb: tight jpeg payload of ", length, " bytes is over the ", maximumCompressedRectangle, "-byte limit")
	}
	if cap(d.payload) < length {
		d.payload = make([]byte, length)
	}
	data := d.payload[:length]
	err = input.readFull(data)
	if err != nil {
		return err
	}
	source, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		return E.Cause(err, "rfb: decode tight jpeg")
	}
	bounds := source.Bounds()
	for line := 0; line < height && line < bounds.Dy(); line++ {
		for column := 0; column < width && column < bounds.Dx(); column++ {
			red, green, blue, _ := source.At(bounds.Min.X+column, bounds.Min.Y+line).RGBA()
			setPixel(framebuffer, x+column, y+line, tightPixel(byte(red>>8), byte(green>>8), byte(blue>>8)))
		}
	}
	return nil
}
