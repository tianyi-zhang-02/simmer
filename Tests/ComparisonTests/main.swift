import Foundation
import WidgetCore

let columns = [["batch":"4","lr":"1","seed":"1"],["batch":"4","lr":"2"]]
precondition(ComparisonTools.differences(columns,only:true)==["lr","seed"])
precondition(ComparisonTools.differences(columns,only:false).count==3)
precondition(ComparisonTools.differences([columns[0]],only:true).count==3)
precondition(ComparisonTools.zoom(0.75,0.25,in:10...90)==30...70)
precondition(ComparisonTools.zoom(-1,2,in:0...90)==0...90)
precondition(ComparisonTools.zoom(0.1,0.101,in:0...90)==nil)
let bytes = Data(#"{"file":"fixture","points":[{"step":0,"loss":1,"elapsed":0},{"step":1,"loss":3,"elapsed":3,"metrics":{"reward":-2}},{"step":3,"loss":0,"elapsed":6,"metrics":{"reward":4}}]}"#.utf8)
let log = try JSONDecoder().decode(TrainingLog.self,from:bytes)
let smoothed = ComparisonTools.samples(log,metric:0,key:nil,time:false,weight:0.5,range:1...3)
precondition(smoothed.map(\.y)==[2,1] && smoothed.map(\.raw)==[3,0])
let custom = ComparisonTools.samples(log,metric:0,key:"reward",time:true,weight:0,range:0...6)
precondition(custom.map(\.x)==[3,6] && custom.map(\.y)==[-2,4])
precondition(log.last(0)==0)
let long = (0...5000).map { ComparisonTools.Sample(x:Double($0),raw:1,y:$0==45 ? -100 : 1) }
let short = ComparisonTools.reduced(long)
precondition(short.count<=1600 && short.contains { $0.y == -100 })
print("Parameter differences, reversed zoom, EMA continuity, custom metrics and extrema passed")

// A zoom between two sparse points keeps both so the line still crosses the plot.
func line(_ range:ClosedRange<Double>,key:String? = nil,weight:Double = 0,neighbors:Bool = true) -> [ComparisonTools.Sample] {
    ComparisonTools.samples(log,metric:0,key:key,time:false,weight:weight,range:range,neighbors:neighbors)
}
let between = line(1.5...2.5)
precondition(between.map(\.x)==[1,3] && line(1.5...2.5,neighbors:false).isEmpty)
precondition(ComparisonTools.visible(between,in:1.5...2.5)==[2.25,0.75])
precondition(line(1...3).map(\.x)==[0,1,3] && line(0...3).map(\.x)==[0,1,3])
precondition(line(1...3,weight:0.5).map(\.y)==[1,2,1])
precondition(ComparisonTools.visible(line(1...3),in:1...3)==[3,0])
// A sample on one side only leaves nothing to draw.
let ahead = line(0...0.5,key:"reward")
precondition(ahead.map(\.x)==[1] && ComparisonTools.visible(ahead,in:0...0.5).isEmpty)
precondition(line(4...9).isEmpty)

precondition(ComparisonTools.limits([])==nil)
let mixed = ComparisonTools.limits([-2,4])!
precondition(mixed.lowerBound < -2 && mixed.lowerBound > -3 && mixed.upperBound > 4 && mixed.upperBound < 5)
let zero = ComparisonTools.limits([0])!, single = ComparisonTools.limits([-7])!
precondition(zero.lowerBound < 0 && zero.upperBound > 0 && single.lowerBound < -7 && single.upperBound > -7)
print("Sparse zoom, edge crossings, negative and single-value limits passed")

// Elapsed times never coincide across runs. Each run reads its own closest sample.
let timed = ComparisonTools.samples(log,metric:0,key:nil,time:true,weight:0,range:0...6)
let offset = Data(#"{"file":"fixture","points":[{"step":0,"loss":5,"elapsed":1.5},{"step":1,"loss":6,"elapsed":4.25},{"step":2,"loss":7,"elapsed":40}]}"#.utf8)
let other = ComparisonTools.samples(try JSONDecoder().decode(TrainingLog.self,from:offset),metric:0,key:nil,time:true,weight:0,range:0...40)
precondition(ComparisonTools.spacing(timed)==3 && ComparisonTools.spacing(other)==2.75)
precondition(ComparisonTools.spacing(Array(timed.prefix(1)))==nil)
precondition(ComparisonTools.nearest(timed,3,within:0)?.raw==3)
precondition(ComparisonTools.nearest(other,3,within:0)==nil)
precondition(ComparisonTools.nearest(other,3,within:3)?.raw==6)
precondition(ComparisonTools.nearest(other,20,within:3)==nil)
precondition(ComparisonTools.nearest(timed,4.9,within:1)==nil && ComparisonTools.nearest(timed,7,within:3)?.x==6)
precondition(ComparisonTools.nearest(timed,-9)?.x==0 && ComparisonTools.nearest([],1)==nil)
print("Exact step lookup, elapsed tolerance, gaps and one-point spacing passed")
