import AppKit
import CoreGraphics

// Bus Connect — original 30-second motion-design concept.
// Coordinates use a 1920 × 1080 artboard. Product cards use demonstration data.
let W = 1920, H = 1080, fps = 60, duration = 30
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let app = root.deletingLastPathComponent()
let logo = NSImage(contentsOf: app.appendingPathComponent("Assets.xcassets/busconnect-logo.imageset/busconnect-logo.png"))!

func col(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
let ink = col(0x142833), muted = col(0x75848E), cyan = col(0x06B6D4), blue = col(0x4196E8), pink = col(0xEC4899)
let paper = col(0xFEFEFF), line = col(0xE9EEF2), pale = col(0xF5F8FB)
func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
func ease(_ x: Double) -> Double { let v = clamp(x); return 1 - pow(1 - v, 4) }
func smooth(_ x: Double) -> Double { let v = clamp(x); return v*v*(3-2*v) }
func lerp(_ a: Double, _ b: Double, _ p: Double) -> Double { a+(b-a)*p }
func progress(_ t: Double, _ at: Double, _ len: Double = 0.7) -> Double { ease((t-at)/len) }
func font(_ s: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { NSFont.systemFont(ofSize: s, weight: weight) }
var g: CGContext!

func textSize(_ str: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGSize {
    (str as NSString).size(withAttributes: [.font:font(size,weight)])
}
func text(_ str: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor = ink, _ weight: NSFont.Weight = .regular) {
    (str as NSString).draw(at: NSPoint(x:x,y:y), withAttributes:[.font:font(size,weight), .foregroundColor:color])
}
func centered(_ str: String, _ y: CGFloat, _ size: CGFloat, _ color: NSColor = ink, _ weight: NSFont.Weight = .regular) {
    text(str, (CGFloat(W)-textSize(str,size,weight).width)/2,y,size,color,weight)
}
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ color: NSColor, stroke: NSColor? = nil) {
    let p = CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:radius,cornerHeight:radius,transform:nil)
    g.addPath(p); g.setFillColor(color.cgColor); g.fillPath()
    if let s=stroke { g.addPath(p); g.setStrokeColor(s.cgColor); g.setLineWidth(1.3); g.strokePath() }
}
func circle(_ x: CGFloat,_ y: CGFloat,_ r: CGFloat,_ c: NSColor) {
    g.setFillColor(c.cgColor);g.fillEllipse(in:CGRect(x:x-r,y:y-r,width:2*r,height:2*r))
}
func stroke(_ points: [CGPoint], _ color: NSColor, _ width: CGFloat) {
    guard let first=points.first else{return};g.beginPath();g.move(to:first)
    for p in points.dropFirst(){g.addLine(to:p)}
    g.setLineWidth(width);g.setLineCap(.round);g.setLineJoin(.round);g.setStrokeColor(color.cgColor);g.strokePath()
}
func layer(_ x: Double = 0,_ y: Double = 0, _ scale: Double = 1, _ alpha: Double = 1, _ draw: () -> Void) {
    guard alpha > 0.001 else{return};g.saveGState();g.translateBy(x:x,y:y);g.scaleBy(x:scale,y:scale);g.setAlpha(alpha);draw();g.restoreGState()
}
func card(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat = 28, _ color: NSColor = .white) {
    g.saveGState();g.setShadow(offset:CGSize(width:0,height:16),blur:48,color:col(0x1A3447,0.085).cgColor)
    rect(x,y,w,h,radius,color);g.restoreGState();rect(x,y,w,h,radius,col(0xFFFFFF,0),stroke:line)
}
func symbol(_ name: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor = ink) {
    guard let im=NSImage(systemSymbolName:name,accessibilityDescription:nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize:size,weight:.medium).applying(.init(paletteColors:[color]))) else{return}
    im.draw(in:NSRect(x:x,y:y,width:size,height:size),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
}
func drawLogo(_ x: CGFloat,_ y: CGFloat,_ width: CGFloat) {
    logo.draw(in:NSRect(x:x,y:y,width:width,height:width*logo.size.height/logo.size.width),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
}
func gradientRect(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ radius:CGFloat,_ colors:[NSColor]) {
    g.saveGState();g.addPath(CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:radius,cornerHeight:radius,transform:nil));g.clip()
    let grad=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors.map{$0.cgColor} as CFArray,locations:nil)!
    g.drawLinearGradient(grad,start:CGPoint(x:x,y:y+h),end:CGPoint(x:x+w,y:y),options:[]);g.restoreGState()
}
func brandFooter(_ demo: Bool = false) {
    text("BUS CONNECT",96,991,15,col(0xA0ABB3),.medium)
    if demo { text("Données de démonstration",1595,991,15,col(0xA0ABB3)) }
}
func grid(_ amount: Double) {
    layer(0,0,1,amount) {
        for x:CGFloat in [230,1690] {stroke([CGPoint(x:x,y:200),CGPoint(x:x,y:875)],line,1)}
        for y:CGFloat in [385,680] {stroke([CGPoint(x:100,y:y),CGPoint(x:1820,y:y)],line,1)}
        for x:CGFloat in [230,1690] {for y:CGFloat in [385,680] {rect(x-3,y-3,6,6,1,col(0xB4C2CA))}}
    }
}
func pill(_ label: String, _ x: CGFloat, _ y: CGFloat, _ color: NSColor = cyan, _ size: CGFloat = 54) {
    let width=textSize(label,size,.medium).width+83
    rect(x,y,width,size+28,15,ink)
    circle(x+26,y+(size+28)/2,7,color)
    text(label,x+46,y+10,size,.white,.medium)
}
func featureTitle(_ prefix:String, _ label:String, _ t:Double, _ color:NSColor=cyan) {
    let a=progress(t,0,0.65)
    let pw=textSize(prefix,54).width
    let lw=textSize(label,54,.medium).width+83
    let x=(1920-pw-lw-26)/2
    layer(0,30*(1-a),1,a) {text(prefix,x,492,54);pill(label,x+pw+26,483,color)}
}
func heading(_ eyebrow:String, _ first:String, _ second:String, _ x:CGFloat, _ y:CGFloat, _ t:Double,_ accent:NSColor=cyan) {
    let a=progress(t,0.1)
    layer(0,35*(1-a),1,a) {
        text(eyebrow,x,y,18,accent,.semibold)
        text(first,x,y+49,64,ink,.medium)
        text(second,x,y+122,64,ink,.medium)
    }
}
func badge(_ label:String,_ x:CGFloat,_ y:CGFloat,_ color:NSColor=cyan,_ w:CGFloat=58) {
    rect(x,y,w,44,11,color);let tw=textSize(label,25,.semibold).width;text(label,x+(w-tw)/2,y+6,25,.white,.semibold)
}
func departures(_ t:Double) {
    card(0,0,864,462)
    text("Prochains passages",34,29,18,muted,.medium)
    text("Gare",34,64,35,ink,.semibold)
    symbol("star",786,47,28,muted)
    rect(34,124,796,1,0,line)
    let rows:[(String,String,String,String,NSColor)] = [
        ("A","Centre-ville","2","À l’heure",cyan),
        ("B","Université","7","À l’heure",blue),
        ("C","Parc des expositions","12","+2 min",pink)
    ]
    for (i,row) in rows.enumerated() {
        let a=progress(t,0.15+Double(i)*0.18,0.65)
        layer(0,24*(1-a),1,a) {
            let y=CGFloat(153+i*97)
            badge(row.0,34,y,row.4)
            text(row.1,111,y-1,25,ink,.medium)
            circle(116,y+45,3.5,i==2 ? pink : cyan)
            text(row.3,127,y+31,18,i==2 ? pink : muted)
            text(row.2,703,y-9,45,ink,.medium)
            text("min",761,y+14,20,muted)
            if i < 2 {rect(111,y+75,719,1,0,line)}
        }
    }
}
func realtimeChip(_ t:Double) {
    card(0,0,253,66,33)
    circle(31,33,6,cyan)
    let pulse=(sin(t*3.3)+1)/2
    circle(31,33,11,col(0x06B6D4,0.12+0.08*pulse))
    text("Temps réel",53,18,23,ink,.medium)
    symbol("wave.3.right",204,20,24,cyan)
}
func cursor(_ x: Double,_ y: Double,_ tap:Double=0) {
    layer(x,y) {
        if tap>0 && tap<1 {g.setStrokeColor(col(0x06B6D4,CGFloat((1-tap)*0.5)).cgColor);g.setLineWidth(2);g.strokeEllipse(in:CGRect(x:-tap*45,y:-tap*45,width:tap*90,height:tap*90))}
        let p=CGMutablePath();p.move(to:CGPoint(x:0,y:0));p.addLine(to:CGPoint(x:3,y:36));p.addLine(to:CGPoint(x:13,y:27));p.addLine(to:CGPoint(x:21,y:42));p.addLine(to:CGPoint(x:29,y:38));p.addLine(to:CGPoint(x:21,y:23));p.addLine(to:CGPoint(x:34,y:21));p.closeSubpath()
        g.saveGState();g.setShadow(offset:CGSize(width:0,height:3),blur:6,color:col(0x0F2635,0.18).cgColor);g.addPath(p);g.setFillColor(ink.cgColor);g.fillPath();g.restoreGState();g.addPath(p);g.setStrokeColor(NSColor.white.cgColor);g.setLineWidth(2);g.strokePath()
    }
}
let routePoints:[CGPoint]=[CGPoint(x:185,y:506),CGPoint(x:185,y:397),CGPoint(x:345,y:397),CGPoint(x:345,y:274),CGPoint(x:539,y:274),CGPoint(x:539,y:153),CGPoint(x:721,y:153),CGPoint(x:721,y:80)]
func pointOnRoute(_ p: Double)->CGPoint {
    var lengths:[CGFloat]=[];var total:CGFloat=0
    for i in 1..<routePoints.count {let a=routePoints[i-1],b=routePoints[i];let l=hypot(b.x-a.x,b.y-a.y);lengths.append(l);total+=l}
    var d=CGFloat(clamp(p))*total
    for i in 0..<lengths.count {if d<=lengths[i] {let a=routePoints[i],b=routePoints[i+1];let z=d/lengths[i];return CGPoint(x:a.x+(b.x-a.x)*z,y:a.y+(b.y-a.y)*z)};d-=lengths[i]}
    return routePoints.last!
}
func mapCard(_ t:Double,_ moving:Bool=true) {
    card(0,0,940,602,28,col(0xF3F6F8))
    g.saveGState();g.addPath(CGPath(roundedRect:CGRect(x:1,y:1,width:938,height:600),cornerWidth:27,cornerHeight:27,transform:nil));g.clip()
    // Original schematic street map, intentionally not a geographical screenshot.
    for row in 0..<5 {for column in 0..<7 {
        let x=CGFloat(column)*154-30;let y=CGFloat(row)*135-36
        rect(x+13,y+13,124,104,13,(row+column)%6 == 0 ? col(0xE4EFE8) : col(0xEAEFF2))
    }}
    for x:CGFloat in [115,270,424,578,732,885] {stroke([CGPoint(x:x,y:-50),CGPoint(x:x,y:650)],.white,17)}
    for y:CGFloat in [86,222,357,492] {stroke([CGPoint(x:-20,y:y),CGPoint(x:970,y:y)],.white,17)}
    stroke([CGPoint(x:920,y:-60),CGPoint(x:805,y:190),CGPoint(x:835,y:400),CGPoint(x:738,y:670)],col(0xD1ECF8),47)
    text("CENTRE-VILLE",74,184,15,col(0x91A2AA),.medium)
    text("PARC",635,435,14,col(0x88A18F),.medium)
    stroke(routePoints,.white,15)
    stroke(routePoints,col(0xD4EDF6),9)
    let p=progress(t,0.0,1.3)
    let routeLimit=Int(p*Double(routePoints.count-1))
    var segment=Array(routePoints.prefix(routeLimit+1))
    if routeLimit<routePoints.count-1 {let f=CGFloat(p*Double(routePoints.count-1)-Double(routeLimit));let a=routePoints[routeLimit],b=routePoints[routeLimit+1];segment.append(CGPoint(x:a.x+(b.x-a.x)*f,y:a.y+(b.y-a.y)*f))}
    stroke(segment,blue,8)
    for index in [0,2,4,6,7] {let pt=routePoints[index];circle(pt.x,pt.y,7,.white);g.setStrokeColor(blue.cgColor);g.setLineWidth(3);g.strokeEllipse(in:CGRect(x:pt.x-7,y:pt.y-7,width:14,height:14))}
    rect(455,306,100,40,10,.white);text("Gare",477,313,19,ink,.medium)
    text("Université",732,62,17,muted,.medium)
    let pos=pointOnRoute(moving ? 0.18+min(t/5.5,1)*0.39 : 0.48)
    let pulse=CGFloat((sin(t*3)+1)/2)
    circle(pos.x,pos.y,34+pulse*8,col(0x06B6D4,0.11))
    g.saveGState();g.setShadow(offset:CGSize(width:0,height:4),blur:12,color:col(0x157FA7,0.2).cgColor)
    rect(pos.x-25,pos.y-25,50,50,15,cyan);g.restoreGState();symbol("bus.fill",pos.x-14,pos.y-14,28,.white)
    g.restoreGState()
    card(23,23,250,58,17)
    badge("A",36,30,cyan,48);text("Centre-ville",100,38,22,ink,.medium)
    rect(870,509,48,67,17,.white,stroke:line);symbol("location.fill",884,525,22,blue)
}
func favoriteCard(_ title:String,_ route:String,_ destination:String,_ mins:String,_ tint:NSColor,_ selected:Bool) {
    card(0,0,580,208)
    symbol(selected ? "star.fill" : "star",518,29,27,selected ? pink : muted)
    text(title,30,27,26,ink,.semibold)
    text("ARRÊT FAVORI",30,68,13,muted,.medium)
    badge(route,30,118,tint)
    text(destination,108,115,22,ink,.medium)
    text("Prochain passage",108,149,17,muted)
    text(mins,458,121,36,ink,.medium);text("min",508,136,18,muted)
}
func bellCard(_ t:Double) {
    card(0,0,576,104,23)
    rect(22,23,57,57,18,col(0xFDF0F7));symbol("bell.badge.fill",37,38,26,pink)
    text("L’info trafic, à portée de main",99,23,22,ink,.medium)
    text("Les infos utiles pour vos lignes.",99,59,18,muted)
}

func scene(_ index:Int,_ u:Double) {
    switch index {
    case 0:
        grid(1-progress(u,2.35,0.65))
        let p=progress(u,0.08,1)
        let z=lerp(1.45,1,p)
        layer(960*(1-z),540*(1-z),z) {
            let words:[(String,Double,NSColor)] = [("Vos",0.02,ink),("trajets,",0.28,ink),("simplement.",0.73,cyan)]
            let widths=words.map{textSize($0.0,79,.medium).width}
            var x=(1920-widths.reduce(0,+)-42)/2
            for (i,v) in words.enumerated(){let a=progress(u,v.1,0.6);layer(0,44*(1-a),1,a){text(v.0,x,478,79,v.2,.medium)};x+=widths[i]+21}
        }
        let a=progress(u,1.4,0.6)
        layer(0,12*(1-a),1,a){centered("Découvrez Bus Connect",619,24,muted)}
    case 1:
        featureTitle("Consultez les", "horaires",u)
    case 2:
        let p=progress(u,0.12,1.3)
        let z=lerp(1.3,1,p), cx=lerp(960,1208,p), cy=lerp(530,535,p)
        layer(cx-432*z,cy-231*z,z){departures(u)}
        heading("PROCHAINS PASSAGES","Le bon horaire.","Au bon moment.",138,325,u-0.9)
        let a=progress(u,1.35)
        layer(136,601+20*(1-a),1,a) {text("Retrouvez les départs",0,0,27,muted);text("de votre arrêt en un regard.",0,42,27,muted)}
        layer(1285,237+25*(1-a),1,a){realtimeChip(u)}
        let c=progress(u,2.1,0.8)
        layer(0,0,1,c*(1-progress(u,4.5,0.5))){cursor(lerp(1710,1560,c),lerp(815,462,c),clamp((u-3)/0.6))}
        brandFooter(true)
    case 3:
        featureTitle("Retrouvez votre bus", "sur la carte",u)
    case 4:
        let a=progress(u,0,0.95)
        layer(742,245+55*(1-a),1,a){mapCard(u)}
        heading("PLAN INTERACTIF","Votre ligne.","Votre repère.",138,330,u-0.15)
        let b=progress(u,0.85)
        layer(136,604+18*(1-b),1,b){text("Explorez les arrêts",0,0,27,muted);text("et suivez votre bus.",0,42,27,muted)}
        let c=progress(u,1.25)
        layer(1037,772+24*(1-c),1,c){card(0,0,502,100,22);badge("A",21,28);text("Prochain arrêt",104,17,17,muted);text("Gare",104,45,26,ink,.semibold);symbol("arrow.right",442,39,25,blue)}
        brandFooter(true)
    case 5:
        featureTitle("Gardez vos", "favoris",u,pink)
    case 6:
        heading("VOTRE QUOTIDIEN","Vos habitudes.","À portée de main.",138,328,u,pink)
        let desc=progress(u,0.7)
        layer(136,600+20*(1-desc),1,desc){text("Enregistrez vos arrêts.",0,0,27,muted);text("Retrouvez vos lignes plus vite.",0,42,27,muted)}
        let a=progress(u,0.05)
        layer(906+50*(1-a),243,1,a){favoriteCard("Gare","A","Centre-ville","2",cyan,u>1.6)}
        let b=progress(u,0.35)
        layer(1000+60*(1-b),475,0.93,b){favoriteCard("Université","B","Gare","7",blue,true)}
        let c=progress(u,2.25)
        layer(886,716+35*(1-c),1,c){bellCard(u)}
        let d=progress(u,0.9,0.7)
        let disappear=1-progress(u,2.0,0.6)
        layer(0,0,1,d*disappear){cursor(lerp(1570,1440,d),lerp(423,295,d),clamp((u-1.6)/0.55))}
        brandFooter(true)
    case 7:
        let p=progress(u,0.08,0.65)
        layer(0,25*(1-p),1,p){centered("Moins chercher.",408,80,ink,.medium)}
        let q=progress(u,0.45,0.65)
        layer(0,25*(1-q),1,q){centered("Mieux bouger.",514,80,cyan,.medium)}
    default:
        let a=progress(u,0.03,1)
        let s=lerp(0.91,1,a)
        layer(960*(1-s),520*(1-s)+20*(1-a),s,a){drawLogo(628,348,664)}
        let b=progress(u,0.5,0.75)
        layer(0,20*(1-b),1,b){centered("Fait avec passion. Pour les usagers.",657,28,muted)}
        let c=progress(u,1.0,0.7)
        layer(0,0,1,c){gradientRect(914,736,92,5,2.5,[cyan,pink])}
    }
}

let starts:[Double]=[0,3,5,10.5,12.5,18,20,25,27]
func drawFrame(_ t:Double) {
    g.setFillColor(paper.cgColor);g.fill(CGRect(x:0,y:0,width:W,height:H))
    var i=0
    for (j,start) in starts.enumerated() where t>=start {i=j}
    let u=t-starts[i]
    // Short zoom-and-dissolve matches the rhythm of the provided reference.
    if i>0 && u<0.32 {
        let p=smooth(u/0.32)
        let oldScale=1+0.045*p
        layer(960*(1-oldScale),540*(1-oldScale),oldScale,1-p){scene(i-1,starts[i]-starts[i-1]+u)}
        let newScale=1.018-0.018*p
        layer(960*(1-newScale),540*(1-newScale),newScale,p){scene(i,u)}
    } else {scene(i,u)}
}

let buffer=UnsafeMutableRawPointer.allocate(byteCount:W*H*4,alignment:64)
defer{buffer.deallocate()}
g=CGContext(data:buffer,width:W,height:H,bitsPerComponent:8,bytesPerRow:W*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue|CGImageAlphaInfo.noneSkipFirst.rawValue)!
g.translateBy(x:0,y:CGFloat(H));g.scaleBy(x:1,y:-1)
NSGraphicsContext.current=NSGraphicsContext(cgContext:g,flipped:true)
g.setShouldAntialias(true);g.setAllowsAntialiasing(true);g.interpolationQuality = .high
let args=CommandLine.arguments
if args.contains("--stills") {
    let times:[Double]=[1.9,4.2,8.3,11.7,15.8,19.2,23.3,26.2,29.2]
    for (i,t) in times.enumerated() {
        autoreleasepool {
            drawFrame(t)
            let bitmap=NSBitmapImageRep(cgImage:g.makeImage()!)
            try! bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("source/frame-\(i).png"))
        }
    }
} else {
    for frame in 0..<(duration*fps) {
        autoreleasepool {drawFrame(Double(frame)/Double(fps));FileHandle.standardOutput.write(Data(bytesNoCopy:buffer,count:W*H*4,deallocator:.none))}
        if frame % (fps*5) == 0 {FileHandle.standardError.write(Data("Rendered \(frame/fps)/\(duration)s\n".utf8))}
    }
}
