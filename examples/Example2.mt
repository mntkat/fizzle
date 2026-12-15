//package Example3 : '/Example3'; 
//package Example : '/Example';
#import "./Example.mt"
#import "./Example3.mt"

using Sys;
using Example3.Vector3;
//import Example.*;

private var z : Float = Float(Example.SumClass.add(1.0f, 2.0f));

public var v := new Vector3(1.0f, 2.0f, z);

print(v.toString());