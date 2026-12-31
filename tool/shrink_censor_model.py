"""Stores the weights of the detection models as int8 (one scale per output channel).

The runtime multiplies them back to float when it loads the model (constant
folding), so the speed doesn't change and the files get four times smaller."""
import sys,ast,json,numpy as np,onnx
from onnx import numpy_helper as nh,helper as oh,TensorProto as T
def shrink(src,dst):
    m=onnx.load(src); g=m.graph
    conv={n.input[1] for n in g.node if n.op_type in('Conv','ConvTranspose')}
    axis={n.input[1]:(1 if n.op_type=='ConvTranspose' else 0) for n in g.node if n.op_type in('Conv','ConvTranspose')}
    names=ast.literal_eval(next((p.value for p in m.metadata_props if p.key=='names'),'{}'))
    inits=[]; nodes=[]
    for t in g.initializer:
        a=nh.to_array(t)
        if t.name in conv and a.dtype==np.float32 and a.size>256:
            ax=axis[t.name]; red=tuple(i for i in range(a.ndim) if i!=ax)
            s=np.maximum(np.abs(a).max(red,keepdims=True),1e-9)/127
            inits+=[nh.from_array(np.round(a/s).astype(np.int8),t.name+'_q'),nh.from_array(s.astype(np.float32),t.name+'_s')]
            nodes+=[oh.make_node('Cast',[t.name+'_q'],[t.name+'_f'],to=T.FLOAT,name=t.name+'_cast'),oh.make_node('Mul',[t.name+'_f',t.name+'_s'],[t.name],name=t.name+'_mul')]
        else: inits.append(t)
    old=list(g.node); del g.node[:]; g.node.extend(nodes+old); del g.initializer[:]; g.initializer.extend(inits)
    del g.value_info[:]
    keep={p.key:p.value for p in m.metadata_props if p.key in('names','license','author')}
    del m.metadata_props[:]
    for k,v in keep.items(): p=m.metadata_props.add(); p.key,p.value=k,v
    m.doc_string=''; m.producer_name=''; 
    for n in g.node: n.doc_string=''
    onnx.checker.check_model(m); onnx.save(m,dst); return names
if __name__=='__main__': print(shrink(sys.argv[1],sys.argv[2]))
