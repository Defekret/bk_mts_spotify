resource "aws_iam_role" "eks" {
  for_each = { cluster = "eks.amazonaws.com", node = "ec2.amazonaws.com" }
  name     = "${local.name}-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = each.value }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.eks["cluster"].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_iam_role_policy_attachment" "nodes" {
  for_each   = toset(["AmazonEKSWorkerNodePolicy", "AmazonEKS_CNI_Policy", "AmazonEC2ContainerRegistryPullOnly"])
  role       = aws_iam_role.eks["node"].name
  policy_arn = "arn:aws:iam::aws:policy/${each.key}"
}

resource "aws_eks_cluster" "music" {
  name     = local.name
  version  = "1.34"
  role_arn = aws_iam_role.eks["cluster"].arn
  vpc_config {
    endpoint_private_access = true
    endpoint_public_access  = false
    subnet_ids              = local.subnet_ids[local.primary]
  }
  depends_on = [aws_iam_role_policy_attachment.cluster]
}

resource "aws_eks_node_group" "apps" {
  for_each        = var.nodes_per_zone
  cluster_name    = aws_eks_cluster.music.name
  node_group_name = "apps-${each.key}"
  node_role_arn   = aws_iam_role.eks["node"].arn
  subnet_ids      = [aws_subnet.private[each.key].id]
  instance_types  = [var.node_type]
  disk_size       = var.node_disk_gib
  capacity_type   = "ON_DEMAND"
  scaling_config {
    min_size     = each.value
    desired_size = each.value
    max_size     = each.value
  }
  depends_on = [aws_iam_role_policy_attachment.nodes, aws_route.outbound, aws_route_table_association.private]
}

resource "aws_eks_addon" "base" {
  for_each     = toset(["eks-pod-identity-agent", "metrics-server"])
  cluster_name = aws_eks_cluster.music.name
  addon_name   = each.key
  depends_on   = [aws_eks_node_group.apps]
}

resource "aws_iam_role" "ebs" {
  name = "${local.name}-ebs"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:RequestTag/eks-cluster-name"           = local.name
          "aws:RequestTag/kubernetes-namespace"       = "kube-system"
          "aws:RequestTag/kubernetes-service-account" = "ebs-csi-controller-sa"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ebs" {
  role       = aws_iam_role.ebs.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

resource "aws_eks_addon" "ebs" {
  cluster_name = aws_eks_cluster.music.name
  addon_name   = "aws-ebs-csi-driver"
  pod_identity_association {
    service_account = "ebs-csi-controller-sa"
    role_arn        = aws_iam_role.ebs.arn
  }
  depends_on = [aws_eks_addon.base, aws_iam_role_policy_attachment.ebs]
}
